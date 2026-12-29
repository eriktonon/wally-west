#![allow(clippy::unwrap_used, clippy::expect_used)]

use axum::body::Body;
use axum::http::{Method, Request, StatusCode};
use axum::routing::get;
use axum::{Json, Router};
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine;
use cost_explorer_backend::config::{Config, OboHeaderMode};
use cost_explorer_backend::jwt::{JtiReplayCache, JwksCache, JwtVerifier};
use cost_explorer_backend::store::CostStore;
use cost_explorer_backend::wally_client::{WallyClient, WallyClientError};
use cost_explorer_backend::webhook::DeliveryLruCache;
use cost_explorer_backend::{build_router, AppState};
use ed25519_dalek::{Signer, SigningKey};
use hmac::{Hmac, Mac};
use http_body_util::BodyExt;
use rand_core::{OsRng, RngCore};
use serde_json::{json, Value};
use sha2::Sha256;
use std::collections::HashMap;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;
use std::time::{SystemTime, UNIX_EPOCH};
use tokio::net::TcpListener;
use tower::ServiceExt;

type HmacSha256 = Hmac<Sha256>;

fn gen_signing_key() -> SigningKey {
    let mut secret = [0u8; 32];
    OsRng.fill_bytes(&mut secret);
    SigningKey::from_bytes(&secret)
}

fn now_unix() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_secs() as i64
}

fn sign_jwt(signing_key: &SigningKey, header: &Value, claims: &Value) -> String {
    let header_b64 = URL_SAFE_NO_PAD.encode(serde_json::to_vec(header).unwrap());
    let payload_b64 = URL_SAFE_NO_PAD.encode(serde_json::to_vec(claims).unwrap());
    let signing_input = format!("{header_b64}.{payload_b64}");
    let sig = signing_key.sign(signing_input.as_bytes());
    let sig_b64 = URL_SAFE_NO_PAD.encode(sig.to_bytes());
    format!("{signing_input}.{sig_b64}")
}

fn default_claims(now: i64, aud: &str, method: &str, jti: &str) -> Value {
    json!({
        "iss": "wally-west",
        "aud": aud,
        "sub": "usr_01HXYZ123456",
        "act": {
            "sub": "wally-west",
            "method": method
        },
        "perms": ["pipelines:read", "runs:read", "events:read"],
        "iat": now,
        "nbf": now,
        "exp": now + 60,
        "jti": jti
    })
}

fn default_header(kid: &str) -> Value {
    json!({
        "alg": "EdDSA",
        "typ": "wally-plugin+jwt",
        "kid": kid
    })
}

fn sign_webhook(secret: &str, ts: i64, body: &[u8]) -> String {
    let mut mac = HmacSha256::new_from_slice(secret.as_bytes()).unwrap();
    mac.update(ts.to_string().as_bytes());
    mac.update(b".");
    mac.update(body);
    let sig_hex = hex::encode(mac.finalize().into_bytes());
    format!("t={ts},v1={sig_hex}")
}

fn build_test_app(signing_key: &SigningKey, kid: &str, webhook_secret: &str) -> Router {
    let mut keys = HashMap::new();
    keys.insert(kid.to_string(), signing_key.verifying_key());

    let config = Config {
        port: 8710,
        plugin_id: "cost-explorer".to_string(),
        wally_url: "http://127.0.0.1:1".to_string(),
        wally_plugin_key: None,
        webhook_secret: Some(webhook_secret.to_string()),
        cost_per_minute: 0.008,
        jwt_leeway_secs: 30,
        obo_header_mode: OboHeaderMode::Jwt,
    };

    let state = Arc::new(AppState {
        jwt_verifier: JwtVerifier::new(
            config.expected_audience(),
            config.jwt_leeway_secs,
            JwksCache::with_static_keys(keys),
        ),
        jti_cache: JtiReplayCache::new(),
        delivery_cache: DeliveryLruCache::new(),
        store: CostStore::new(config.cost_per_minute),
        wally_client: WallyClient::new(
            config.wally_url.clone(),
            config.wally_plugin_key.clone(),
            config.obo_header_mode,
        )
        .unwrap(),
        config,
    });

    build_router(state)
}

async fn read_json(resp: axum::response::Response) -> Value {
    let bytes = resp.into_body().collect().await.unwrap().to_bytes();
    serde_json::from_slice(&bytes).unwrap()
}

#[tokio::test]
async fn healthz_requires_no_token_and_exposes_only_status() {
    let sk = gen_signing_key();
    let app = build_test_app(&sk, "kid-1", "whsec_test");

    let resp = app
        .oneshot(
            Request::builder()
                .uri("/healthz")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();

    assert_eq!(resp.status(), StatusCode::OK);
    let body = read_json(resp).await;
    assert_eq!(body, json!({"status": "ok"}));
}

#[tokio::test]
async fn jwt_valid_allows_summary_and_cost() {
    let sk = gen_signing_key();
    let app = build_test_app(&sk, "kid-1", "whsec_test");
    let now = now_unix();
    let token = sign_jwt(
        &sk,
        &default_header("kid-1"),
        &default_claims(now, "plugin:cost-explorer", "salus_session", "jti-1"),
    );

    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .uri("/v1/summary")
                .header("x-wally-plugin-token", &token)
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    let summary = read_json(resp).await;
    assert_eq!(summary["authenticated_user"], json!(true));
    assert_eq!(summary["source"], json!("demo"));

    let resp_cost = app
        .oneshot(
            Request::builder()
                .uri("/v1/cost?pipeline_id=payments-api")
                .header("x-wally-plugin-token", &token)
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp_cost.status(), StatusCode::OK);
    let cost = read_json(resp_cost).await;
    assert_eq!(cost["pipeline_id"], json!("payments-api"));
    assert_eq!(cost["run_count"], json!(4));
}

#[tokio::test]
async fn jwt_expired_is_rejected() {
    let sk = gen_signing_key();
    let app = build_test_app(&sk, "kid-1", "whsec_test");
    let old = now_unix() - 300;
    let token = sign_jwt(
        &sk,
        &default_header("kid-1"),
        &default_claims(old, "plugin:cost-explorer", "salus_session", "jti-exp"),
    );

    let resp = app
        .oneshot(
            Request::builder()
                .uri("/v1/summary")
                .header("x-wally-plugin-token", &token)
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::UNAUTHORIZED);
}

#[tokio::test]
async fn jwt_wrong_aud_is_rejected() {
    let sk = gen_signing_key();
    let app = build_test_app(&sk, "kid-1", "whsec_test");
    let now = now_unix();
    let token = sign_jwt(
        &sk,
        &default_header("kid-1"),
        &default_claims(now, "plugin:other-plugin", "salus_session", "jti-aud"),
    );

    let resp = app
        .oneshot(
            Request::builder()
                .uri("/v1/summary")
                .header("x-wally-plugin-token", &token)
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::UNAUTHORIZED);
}

#[tokio::test]
async fn jwt_wrong_alg_typ_and_forbidden_headers_are_rejected() {
    let sk = gen_signing_key();
    let app = build_test_app(&sk, "kid-1", "whsec_test");
    let now = now_unix();
    let claims = default_claims(now, "plugin:cost-explorer", "salus_session", "jti-hdr");

    let bad_headers = [
        json!({"alg": "none", "typ": "wally-plugin+jwt", "kid": "kid-1"}),
        json!({"alg": "HS256", "typ": "wally-plugin+jwt", "kid": "kid-1"}),
        json!({"alg": "EdDSA", "typ": "JWT", "kid": "kid-1"}),
        json!({"alg": "EdDSA", "typ": "wally-plugin+jwt", "kid": "kid-1", "crit": ["exp"]}),
        json!({"alg": "EdDSA", "typ": "wally-plugin+jwt", "kid": "kid-1", "jku": "https://evil/jwks"}),
        json!({"alg": "EdDSA", "typ": "wally-plugin+jwt", "kid": "kid-1", "jwk": {"kty": "OKP"}}),
    ];

    for hdr in bad_headers {
        let token = sign_jwt(&sk, &hdr, &claims);
        let resp = app
            .clone()
            .oneshot(
                Request::builder()
                    .uri("/v1/summary")
                    .header("x-wally-plugin-token", &token)
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(
            resp.status(),
            StatusCode::UNAUTHORIZED,
            "Header {hdr} must be rejected"
        );
    }
}

#[tokio::test]
async fn jwt_unknown_kid_is_rejected_and_jwks_refetch_is_rate_limited() {
    let sk = gen_signing_key();
    let kid = "kid-live";
    let x_b64 = URL_SAFE_NO_PAD.encode(sk.verifying_key().to_bytes());
    let hits = Arc::new(AtomicUsize::new(0));
    let hits_clone = Arc::clone(&hits);

    let jwks_router = Router::new().route(
        "/api/v1/x/.well-known/jwks.json",
        get(move || {
            let hits = Arc::clone(&hits_clone);
            let x_b64 = x_b64.clone();
            async move {
                hits.fetch_add(1, Ordering::SeqCst);
                Json(json!({
                    "keys": [{
                        "kty": "OKP",
                        "crv": "Ed25519",
                        "x": x_b64,
                        "kid": kid,
                        "use": "sig",
                        "alg": "EdDSA"
                    }]
                }))
            }
        }),
    );

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        axum::serve(listener, jwks_router).await.unwrap();
    });

    let jwks_url = format!("http://{addr}/api/v1/x/.well-known/jwks.json");
    let verifier = JwtVerifier::new(
        "plugin:cost-explorer".to_string(),
        30,
        JwksCache::new(jwks_url).unwrap(),
    );

    let now = now_unix();
    let claims = default_claims(now, "plugin:cost-explorer", "salus_session", "jti-kid");

    // 1st call with unknown kid triggers 1 JWKS fetch, still fails because kid is unknown.
    let unknown_tok = sign_jwt(&sk, &default_header("kid-missing"), &claims);
    assert!(verifier.verify_at(&unknown_tok, now).await.is_err());
    assert_eq!(hits.load(Ordering::SeqCst), 1);

    // 2nd call immediately with another unknown kid MUST NOT refetch (rate-limited 1 / 10s).
    let unknown_tok2 = sign_jwt(&sk, &default_header("kid-missing-2"), &claims);
    assert!(verifier.verify_at(&unknown_tok2, now).await.is_err());
    assert_eq!(hits.load(Ordering::SeqCst), 1);

    // Known kid fetched during the 1st call succeeds offline from cache without extra fetch.
    let valid_tok = sign_jwt(&sk, &default_header(kid), &claims);
    assert!(verifier.verify_at(&valid_tok, now).await.is_ok());
    assert_eq!(hits.load(Ordering::SeqCst), 1);
}

#[tokio::test]
async fn local_network_is_unauthenticated_and_jti_replay_returns_409() {
    let sk = gen_signing_key();
    let app = build_test_app(&sk, "kid-1", "whsec_test");
    let now = now_unix();

    // local_network: allowed on read with authenticated_user=false, rejected on mutation.
    let lan_tok = sign_jwt(
        &sk,
        &default_header("kid-1"),
        &default_claims(now, "plugin:cost-explorer", "local_network", "jti-lan"),
    );

    let resp_read = app
        .clone()
        .oneshot(
            Request::builder()
                .uri("/v1/summary")
                .header("x-wally-plugin-token", &lan_tok)
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp_read.status(), StatusCode::OK);
    assert_eq!(
        read_json(resp_read).await["authenticated_user"],
        json!(false)
    );

    let resp_mut_lan = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/v1/cost/recalculate")
                .header("x-wally-plugin-token", &lan_tok)
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp_mut_lan.status(), StatusCode::UNAUTHORIZED);

    // Authenticated user mutation: 1st call 200 OK, 2nd call with same jti -> 409 Conflict.
    let user_tok = sign_jwt(
        &sk,
        &default_header("kid-1"),
        &default_claims(now, "plugin:cost-explorer", "salus_session", "jti-mut-1"),
    );

    let first = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/v1/cost/recalculate")
                .header("x-wally-plugin-token", &user_tok)
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(first.status(), StatusCode::OK);

    let replay = app
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/v1/cost/recalculate")
                .header("x-wally-plugin-token", &user_tok)
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(replay.status(), StatusCode::CONFLICT);
}

#[tokio::test]
async fn webhook_valid_dual_sig_replay_bad_sig_and_expired_timestamp() {
    let sk = gen_signing_key();
    let secret = "whsec_super_secret_key_for_tests";
    let app = build_test_app(&sk, "kid-1", secret);
    let now = now_unix();

    let payload = serde_json::to_vec(&json!({
        "v": 1,
        "id": "deliv-001",
        "type": "run_finished",
        "occurred_at": "2026-12-27T17:00:00Z",
        "plugin": "cost-explorer",
        "data": {
            "pipeline_id": "billing-ci",
            "pipeline_name": "Billing CI",
            "run_id": "run-900",
            "status": "succeeded",
            "revision": "abc1234",
            "duration_ms": 120000
        }
    }))
    .unwrap();

    // 1) Valid webhook (also testing dual v1 signatures during secret rotation overlap).
    let sig_valid = sign_webhook(secret, now, &payload);
    let dual_sig = format!("{sig_valid},v1={}", "00".repeat(32));

    let resp_ok = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/webhooks/wally")
                .header("content-type", "application/json")
                .header("x-wally-event", "run_finished")
                .header("x-wally-delivery", "deliv-001")
                .header("x-wally-signature", &dual_sig)
                .body(Body::from(payload.clone()))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp_ok.status(), StatusCode::OK);
    assert_eq!(
        read_json(resp_ok).await,
        json!({"accepted": true, "duplicate": false})
    );

    // 2) Replay of same delivery ID -> ignored (idempotent), count does NOT increase.
    let resp_replay = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/webhooks/wally")
                .header("content-type", "application/json")
                .header("x-wally-event", "run_finished")
                .header("x-wally-delivery", "deliv-001")
                .header("x-wally-signature", &sig_valid)
                .body(Body::from(payload.clone()))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp_replay.status(), StatusCode::OK);
    assert_eq!(
        read_json(resp_replay).await,
        json!({"accepted": false, "duplicate": true})
    );

    // Verify aggregated cost in /v1/summary: 120,000 ms = 2 min * 0.008 = 0.016 USD, 1 run only.
    let token = sign_jwt(
        &sk,
        &default_header("kid-1"),
        &default_claims(now, "plugin:cost-explorer", "salus_session", "jti-sum"),
    );
    let resp_sum = app
        .clone()
        .oneshot(
            Request::builder()
                .uri("/v1/summary")
                .header("x-wally-plugin-token", &token)
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    let sum = read_json(resp_sum).await;
    assert_eq!(sum["source"], json!("webhook"));
    assert_eq!(sum["total_runs"], json!(1));
    assert_eq!(sum["total_cost_usd"], json!(0.016));

    // 3) Wrong signature -> 401.
    let bad_sig = sign_webhook("wrong_secret", now, &payload);
    let resp_bad = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/webhooks/wally")
                .header("content-type", "application/json")
                .header("x-wally-event", "run_finished")
                .header("x-wally-delivery", "deliv-002")
                .header("x-wally-signature", &bad_sig)
                .body(Body::from(payload.clone()))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp_bad.status(), StatusCode::UNAUTHORIZED);

    // 4) Timestamp outside 300s window -> 401.
    let stale_ts = now - 301;
    let stale_sig = sign_webhook(secret, stale_ts, &payload);
    let resp_stale = app
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/webhooks/wally")
                .header("content-type", "application/json")
                .header("x-wally-event", "run_finished")
                .header("x-wally-delivery", "deliv-003")
                .header("x-wally-signature", &stale_sig)
                .body(Body::from(payload))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp_stale.status(), StatusCode::UNAUTHORIZED);
}

#[tokio::test]
async fn wally_client_sends_plugin_key_and_obo_and_handles_403_obo_required() {
    let mock_router = Router::new().route(
        "/api/v1/runs",
        get(|headers: axum::http::HeaderMap| async move {
            let auth = headers
                .get("authorization")
                .and_then(|v| v.to_str().ok())
                .unwrap_or("");
            if auth != "Bearer wally_plg_12345678_secretvalue" {
                return (
                    StatusCode::UNAUTHORIZED,
                    Json(json!({"error": "unauthorized"})),
                );
            }
            if headers.get("x-wally-on-behalf-of").is_none() {
                return (
                    StatusCode::FORBIDDEN,
                    Json(json!({"error": "obo_required"})),
                );
            }
            (
                StatusCode::OK,
                Json(json!({
                    "runs": [{
                        "id": "run-live-1",
                        "pipeline_id": "payments-api",
                        "pipeline_name": "Payments API",
                        "status": "succeeded",
                        "revision": "deadbeef",
                        "duration_ms": 60000
                    }]
                })),
            )
        }),
    );

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        axum::serve(listener, mock_router).await.unwrap();
    });

    let client = WallyClient::new(
        format!("http://{addr}"),
        Some("wally_plg_12345678_secretvalue".to_string()),
        OboHeaderMode::Jwt,
    )
    .unwrap();

    // Without OBO -> 403 obo_required detected cleanly.
    let err = client
        .fetch_pipeline_runs("payments-api", None, None, 0.008)
        .await
        .unwrap_err();
    assert!(matches!(err, WallyClientError::OboRequired));

    // With OBO -> returns live runs with computed cost.
    let (pname, runs) = client
        .fetch_pipeline_runs(
            "payments-api",
            Some("dummy.jwt.token"),
            Some("jti-1"),
            0.008,
        )
        .await
        .unwrap();
    assert_eq!(pname, "Payments API");
    assert_eq!(runs.len(), 1);
    assert_eq!(runs[0].estimated_cost_usd, 0.008);
}

#[tokio::test]
async fn wally_client_parses_real_data_envelope_with_steps_duration_and_inserted_at() {
    let mock_router = Router::new().route(
        "/api/v1/runs",
        get(|| async {
            (
                StatusCode::OK,
                Json(json!({
                    "data": [
                        {
                            "id": "run-real-1",
                            "pipeline_id": "payments-api",
                            "pipeline_name": "Payments API",
                            "status": "succeeded",
                            "revision": "cafebabe",
                            "duration_ms": null,
                            "steps": [
                                { "name": "build", "duration_ms": 20000 },
                                { "name": "test", "duration_ms": 40000 },
                                { "name": "notify", "duration_ms": null }
                            ],
                            "finished_at": null,
                            "created_at": null,
                            "inserted_at": "2026-12-27T17:30:00Z"
                        },
                        {
                            "id": "run-other-pipeline",
                            "pipeline_id": "other-svc",
                            "status": "succeeded",
                            "duration_ms": 99999
                        }
                    ]
                })),
            )
        }),
    );

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        axum::serve(listener, mock_router).await.unwrap();
    });

    let client = WallyClient::new(
        format!("http://{addr}"),
        Some("wally_plg_12345678_secretvalue".to_string()),
        OboHeaderMode::Jwt,
    )
    .unwrap();

    let (pname, runs) = client
        .fetch_pipeline_runs(
            "payments-api",
            Some("dummy.jwt.token"),
            Some("jti-2"),
            0.008,
        )
        .await
        .unwrap();

    assert_eq!(pname, "Payments API");
    assert_eq!(runs.len(), 1);
    assert_eq!(runs[0].run_id, "run-real-1");
    assert_eq!(runs[0].duration_ms, 60000);
    assert_eq!(runs[0].estimated_cost_usd, 0.008);
    assert_eq!(runs[0].occurred_at, "2026-12-27T17:30:00Z");
}

#[tokio::test]
async fn webhook_accepts_null_revision_and_null_pipeline_name() {
    let sk = gen_signing_key();
    let secret = "whsec_null_fields_regression_test";
    let app = build_test_app(&sk, "kid-1", secret);
    let now = now_unix();

    let payload = serde_json::to_vec(&json!({
        "v": 1,
        "id": "deliv-null-fields-001",
        "type": "run_finished",
        "occurred_at": "2026-12-27T18:00:00Z",
        "plugin": "cost-explorer",
        "data": {
            "pipeline_id": "manual-deploy",
            "pipeline_name": null,
            "run_id": "run-null-1",
            "status": "succeeded",
            "revision": null,
            "duration_ms": 30000
        }
    }))
    .unwrap();

    let sig = sign_webhook(secret, now, &payload);
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/webhooks/wally")
                .header("content-type", "application/json")
                .header("x-wally-event", "run_finished")
                .header("x-wally-delivery", "deliv-null-fields-001")
                .header("x-wally-signature", &sig)
                .body(Body::from(payload))
                .unwrap(),
        )
        .await
        .unwrap();

    assert_eq!(resp.status(), StatusCode::OK);
    assert_eq!(
        read_json(resp).await,
        json!({"accepted": true, "duplicate": false})
    );

    let token = sign_jwt(
        &sk,
        &default_header("kid-1"),
        &default_claims(now, "plugin:cost-explorer", "salus_session", "jti-null-sum"),
    );
    let resp_sum = app
        .oneshot(
            Request::builder()
                .uri("/v1/summary")
                .header("x-wally-plugin-token", &token)
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp_sum.status(), StatusCode::OK);
    let sum = read_json(resp_sum).await;
    assert_eq!(sum["source"], json!("webhook"));
    assert_eq!(sum["total_runs"], json!(1));
    assert_eq!(sum["total_cost_usd"], json!(0.004));
    assert_eq!(sum["pipelines"][0]["pipeline_id"], json!("manual-deploy"));
    assert_eq!(sum["pipelines"][0]["pipeline_name"], json!("manual-deploy"));
}
