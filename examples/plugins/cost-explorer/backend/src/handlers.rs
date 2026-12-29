use crate::error::AppError;
use crate::jwt::PluginClaims;
use crate::store::{NewRunInput, PipelineCostResponse, SummaryResponse};
use crate::webhook::{verify_webhook_signature, RunFinishedData, WebhookEnvelope};
use crate::AppState;
use axum::body::Bytes;
use axum::extract::{FromRequestParts, Query, State};
use axum::http::request::Parts;
use axum::http::HeaderMap;
use axum::Json;
use serde::{Deserialize, Serialize};
use std::sync::Arc;

/// Authenticated gateway request extracted from `X-Wally-Plugin-Token`.
#[derive(Debug, Clone)]
pub struct PluginAuth {
    pub claims: PluginClaims,
    /// Raw JWT kept strictly in-memory for OBO delegation (never logged).
    raw_token: String,
}

impl PluginAuth {
    pub fn raw_token(&self) -> &str {
        &self.raw_token
    }
}

impl FromRequestParts<Arc<AppState>> for PluginAuth {
    type Rejection = AppError;

    async fn from_request_parts(
        parts: &mut Parts,
        state: &Arc<AppState>,
    ) -> Result<Self, Self::Rejection> {
        let token = parts
            .headers
            .get("x-wally-plugin-token")
            .and_then(|v| v.to_str().ok())
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .ok_or(AppError::Unauthorized("missing_plugin_token"))?;

        let claims = state.jwt_verifier.verify(token).await?;
        Ok(Self {
            claims,
            raw_token: token.to_string(),
        })
    }
}

#[derive(Serialize)]
pub struct HealthResponse {
    pub status: &'static str,
}

/// `GET /healthz` — unauthenticated, exposes no secrets or dependency versions (1D-8).
pub async fn healthz() -> Json<HealthResponse> {
    Json(HealthResponse { status: "ok" })
}

/// `GET /v1/summary` — protected by offline EdDSA JWT validation.
pub async fn get_summary(
    State(state): State<Arc<AppState>>,
    auth: PluginAuth,
) -> Result<Json<SummaryResponse>, AppError> {
    if !auth.claims.has_perm("pipelines:read") && !auth.claims.has_perm("runs:read") {
        return Err(AppError::Forbidden("missing_required_permission"));
    }

    let authenticated_user = auth.claims.is_authenticated_user();
    let summary = state.store.summary(authenticated_user).await;
    Ok(Json(summary))
}

#[derive(Debug, Deserialize)]
pub struct CostQuery {
    pub pipeline_id: Option<String>,
}

/// `GET /v1/cost?pipeline_id=<id>` — protected by offline EdDSA JWT validation.
/// Calls back to Wally West using API key + OBO when serving an authenticated user.
pub async fn get_pipeline_cost(
    State(state): State<Arc<AppState>>,
    auth: PluginAuth,
    Query(query): Query<CostQuery>,
) -> Result<Json<PipelineCostResponse>, AppError> {
    if !auth.claims.has_perm("runs:read") {
        return Err(AppError::Forbidden("missing_runs_read_permission"));
    }

    let pipeline_id = query
        .pipeline_id
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty() && s.len() <= 128)
        .ok_or(AppError::BadRequest("missing_pipeline_id"))?;

    let authenticated_user = auth.claims.is_authenticated_user();

    // Only attempt OBO call back to Wally when serving an authenticated user (not local_network).
    let external_runs = if authenticated_user {
        match state
            .wally_client
            .fetch_pipeline_runs(
                pipeline_id,
                Some(auth.raw_token()),
                Some(&auth.claims.jti),
                state.store.cost_per_minute(),
            )
            .await
        {
            Ok((name, runs)) if !runs.is_empty() => Some((name, runs)),
            Ok(_) => None,
            Err(_) => None,
        }
    } else {
        None
    };

    let response = state
        .store
        .pipeline_cost(pipeline_id, authenticated_user, external_runs)
        .await;
    Ok(Json(response))
}

#[derive(Serialize)]
pub struct RecalculateResponse {
    pub recalculated_runs: usize,
    pub cost_per_minute: f64,
}

/// `POST /v1/cost/recalculate` — mutating endpoint demonstrating `jti` replay protection (1D-2)
/// and rejection of `local_network` unauthenticated sessions (1D-4).
pub async fn recalculate_costs(
    State(state): State<Arc<AppState>>,
    auth: PluginAuth,
) -> Result<Json<RecalculateResponse>, AppError> {
    if !auth.claims.is_authenticated_user() {
        return Err(AppError::Unauthorized("unauthenticated_local_network"));
    }
    if !auth.claims.has_perm("runs:read") {
        return Err(AppError::Forbidden("missing_runs_read_permission"));
    }

    // Reject replay of the same `jti` on mutations with 409 Conflict (TM-19 / 1D-2).
    state.jti_cache.check_and_record(&auth.claims.jti).await?;

    let recalculated_runs = state.store.recalculate_all().await;
    Ok(Json(RecalculateResponse {
        recalculated_runs,
        cost_per_minute: state.store.cost_per_minute(),
    }))
}

#[derive(Serialize)]
pub struct WebhookResponse {
    pub accepted: bool,
    pub duplicate: bool,
}

/// `POST /webhooks/wally` — HMAC-SHA256 verified webhook receiver with 300s window
/// and bounded delivery ID LRU against replay (1D-3).
pub async fn receive_webhook(
    State(state): State<Arc<AppState>>,
    headers: HeaderMap,
    body: Bytes,
) -> Result<Json<WebhookResponse>, AppError> {
    let secret = state
        .config
        .webhook_secret
        .as_deref()
        .ok_or(AppError::ServiceUnavailable(
            "webhook_secret_not_configured",
        ))?;

    let signature_header = headers
        .get("x-wally-signature")
        .and_then(|v| v.to_str().ok())
        .ok_or(AppError::Unauthorized("missing_webhook_signature"))?;

    verify_webhook_signature(secret, signature_header, &body)?;

    let delivery_id = headers
        .get("x-wally-delivery")
        .and_then(|v| v.to_str().ok())
        .map(str::trim)
        .filter(|s| !s.is_empty() && s.len() <= 128)
        .ok_or(AppError::BadRequest("missing_delivery_id"))?;

    if !state.delivery_cache.record_if_fresh(delivery_id).await {
        return Ok(Json(WebhookResponse {
            accepted: false,
            duplicate: true,
        }));
    }

    let envelope: WebhookEnvelope =
        serde_json::from_slice(&body).map_err(|_| AppError::BadRequest("invalid_webhook_json"))?;

    if envelope.v != 1 {
        return Err(AppError::BadRequest("unsupported_webhook_version"));
    }

    if envelope.event_type == "run_finished" {
        let data: RunFinishedData = serde_json::from_value(envelope.data)
            .map_err(|_| AppError::BadRequest("invalid_run_finished_payload"))?;

        let pipeline_name = if data.pipeline_name.is_empty() {
            data.pipeline_id.clone()
        } else {
            data.pipeline_name
        };

        state
            .store
            .record_run(NewRunInput {
                pipeline_id: data.pipeline_id,
                pipeline_name,
                run_id: data.run_id,
                status: data.status,
                revision: data.revision,
                duration_ms: data.duration_ms,
                occurred_at: envelope.occurred_at,
            })
            .await;
    }

    Ok(Json(WebhookResponse {
        accepted: true,
        duplicate: false,
    }))
}
