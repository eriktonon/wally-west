use crate::error::AppError;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine;
use ed25519_dalek::{Signature, Verifier, VerifyingKey};
use serde::Deserialize;
use serde_json::Value;
use std::collections::{HashMap, VecDeque};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use tokio::sync::RwLock;

pub const EXPECTED_ISS: &str = "wally-west";
pub const EXPECTED_TYP: &str = "wally-plugin+jwt";
pub const EXPECTED_ALG: &str = "EdDSA";
const JWKS_REFETCH_MIN_INTERVAL: Duration = Duration::from_secs(10);
const JTI_CACHE_TTL: Duration = Duration::from_secs(120);
const JTI_CACHE_MAX_ENTRIES: usize = 10_000;

#[derive(Debug, Clone, Deserialize)]
pub struct ActorClaim {
    pub sub: String,
    pub method: String,
}

#[derive(Debug, Clone, Deserialize)]
pub struct PluginClaims {
    pub iss: String,
    pub aud: String,
    pub sub: String,
    pub act: ActorClaim,
    #[serde(default)]
    pub perms: Vec<String>,
    pub iat: i64,
    pub nbf: i64,
    pub exp: i64,
    pub jti: String,
}

impl PluginClaims {
    /// Contract §6.3 / 1D-4: `local_network` MUST be treated as unauthenticated user identity.
    pub fn is_authenticated_user(&self) -> bool {
        self.act.method != "local_network"
    }

    pub fn has_perm(&self, perm: &str) -> bool {
        self.perms.iter().any(|p| p == perm)
    }
}

#[derive(Debug, Deserialize)]
struct JwksDocument {
    keys: Vec<JwkEntry>,
}

#[derive(Debug, Deserialize)]
struct JwkEntry {
    kty: String,
    crv: Option<String>,
    x: Option<String>,
    kid: Option<String>,
    alg: Option<String>,
}

struct JwksState {
    keys: HashMap<String, VerifyingKey>,
    last_fetch: Option<Instant>,
}

pub struct JwksCache {
    jwks_url: Option<String>,
    http: reqwest::Client,
    state: RwLock<JwksState>,
}

impl JwksCache {
    pub fn new(jwks_url: String) -> Result<Self, reqwest::Error> {
        let http = reqwest::Client::builder()
            .timeout(Duration::from_secs(5))
            .connect_timeout(Duration::from_secs(2))
            .redirect(reqwest::redirect::Policy::none())
            .build()?;

        Ok(Self {
            jwks_url: Some(jwks_url),
            http,
            state: RwLock::new(JwksState {
                keys: HashMap::new(),
                last_fetch: None,
            }),
        })
    }

    /// Creates a cache pre-populated with static keys (used in offline tests).
    pub fn with_static_keys(keys: HashMap<String, VerifyingKey>) -> Self {
        Self {
            jwks_url: None,
            http: reqwest::Client::new(),
            state: RwLock::new(JwksState {
                keys,
                last_fetch: Some(Instant::now()),
            }),
        }
    }

    pub async fn get_key(&self, kid: &str) -> Option<VerifyingKey> {
        {
            let guard = self.state.read().await;
            if let Some(key) = guard.keys.get(kid) {
                return Some(*key);
            }
        }

        self.maybe_refetch().await;

        let guard = self.state.read().await;
        guard.keys.get(kid).copied()
    }

    async fn maybe_refetch(&self) {
        let Some(ref url) = self.jwks_url else {
            return;
        };

        {
            let guard = self.state.read().await;
            if let Some(last) = guard.last_fetch {
                if last.elapsed() < JWKS_REFETCH_MIN_INTERVAL {
                    return;
                }
            }
        }

        // Acquire write lock to enforce at most 1 refetch per 10 seconds (§6.4 / 1D-1).
        let mut guard = self.state.write().await;
        if let Some(last) = guard.last_fetch {
            if last.elapsed() < JWKS_REFETCH_MIN_INTERVAL {
                return;
            }
        }
        guard.last_fetch = Some(Instant::now());

        let resp = match self.http.get(url).send().await {
            Ok(r) if r.status().is_success() => r,
            Ok(r) => {
                tracing::warn!(status = r.status().as_u16(), "JWKS fetch returned non-2xx");
                return;
            }
            Err(_) => {
                tracing::warn!("JWKS fetch failed");
                return;
            }
        };

        let doc: JwksDocument = match resp.json().await {
            Ok(d) => d,
            Err(_) => {
                tracing::warn!("JWKS response body was not valid JSON");
                return;
            }
        };

        let mut parsed = HashMap::new();
        for entry in doc.keys {
            if entry.kty != "OKP" {
                continue;
            }
            if entry.crv.as_deref() != Some("Ed25519") {
                continue;
            }
            if let Some(ref alg) = entry.alg {
                if alg != EXPECTED_ALG {
                    continue;
                }
            }
            let (Some(kid), Some(x_b64)) = (entry.kid, entry.x) else {
                continue;
            };
            if !is_safe_kid(&kid) {
                continue;
            }
            let Ok(x_bytes) = URL_SAFE_NO_PAD.decode(x_b64.as_bytes()) else {
                continue;
            };
            let Ok(key_bytes): Result<[u8; 32], _> = x_bytes.try_into() else {
                continue;
            };
            if let Ok(vk) = VerifyingKey::from_bytes(&key_bytes) {
                parsed.insert(kid, vk);
            }
        }

        if !parsed.is_empty() {
            guard.keys = parsed;
        }
    }
}

pub struct JwtVerifier {
    expected_audience: String,
    leeway_secs: i64,
    jwks: JwksCache,
}

impl JwtVerifier {
    pub fn new(expected_audience: String, leeway_secs: i64, jwks: JwksCache) -> Self {
        Self {
            expected_audience,
            leeway_secs: leeway_secs.clamp(0, 60),
            jwks,
        }
    }

    pub async fn verify(&self, token: &str) -> Result<PluginClaims, AppError> {
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_secs() as i64)
            .unwrap_or(0);
        self.verify_at(token, now).await
    }

    pub async fn verify_at(&self, token: &str, now_unix: i64) -> Result<PluginClaims, AppError> {
        // Strictly 3 segments separated by '.'.
        let mut parts = token.split('.');
        let (Some(header_b64), Some(payload_b64), Some(sig_b64), None) =
            (parts.next(), parts.next(), parts.next(), parts.next())
        else {
            return Err(AppError::Unauthorized("malformed_jwt"));
        };

        if header_b64.is_empty() || payload_b64.is_empty() || sig_b64.is_empty() {
            return Err(AppError::Unauthorized("malformed_jwt"));
        }

        // Decode header strictly as canonical base64url without padding.
        let header_bytes = URL_SAFE_NO_PAD
            .decode(header_b64.as_bytes())
            .map_err(|_| AppError::Unauthorized("invalid_header_encoding"))?;
        let header_val: Value = serde_json::from_slice(&header_bytes)
            .map_err(|_| AppError::Unauthorized("invalid_header_json"))?;
        let header_obj = header_val
            .as_object()
            .ok_or(AppError::Unauthorized("invalid_header_json"))?;

        // Reject any extra/dangerous header fields (`crit`, `jku`, `jwk`, `x5u`, `x5c`, etc.).
        if header_obj.len() != 3 {
            return Err(AppError::Unauthorized("disallowed_jwt_header"));
        }
        let alg = header_obj
            .get("alg")
            .and_then(Value::as_str)
            .ok_or(AppError::Unauthorized("missing_alg"))?;
        let typ = header_obj
            .get("typ")
            .and_then(Value::as_str)
            .ok_or(AppError::Unauthorized("missing_typ"))?;
        let kid = header_obj
            .get("kid")
            .and_then(Value::as_str)
            .ok_or(AppError::Unauthorized("missing_kid"))?;

        if alg != EXPECTED_ALG {
            return Err(AppError::Unauthorized("unsupported_alg"));
        }
        if typ != EXPECTED_TYP {
            return Err(AppError::Unauthorized("invalid_typ"));
        }
        if !is_safe_kid(kid) {
            return Err(AppError::Unauthorized("invalid_kid"));
        }

        // Decode signature: Ed25519 signature MUST be exactly 64 bytes.
        let sig_bytes = URL_SAFE_NO_PAD
            .decode(sig_b64.as_bytes())
            .map_err(|_| AppError::Unauthorized("invalid_signature_encoding"))?;
        let sig_arr: [u8; 64] = sig_bytes
            .try_into()
            .map_err(|_| AppError::Unauthorized("invalid_signature_length"))?;
        let signature = Signature::from_bytes(&sig_arr);

        // Lookup public key by kid (rate-limited JWKS refetch on miss).
        let verifying_key = self
            .jwks
            .get_key(kid)
            .await
            .ok_or(AppError::Unauthorized("unknown_kid"))?;

        let signing_input = format!("{header_b64}.{payload_b64}");
        verifying_key
            .verify(signing_input.as_bytes(), &signature)
            .map_err(|_| AppError::Unauthorized("invalid_signature"))?;

        // Decode claims (unknown claims are ignored per §6.1).
        let payload_bytes = URL_SAFE_NO_PAD
            .decode(payload_b64.as_bytes())
            .map_err(|_| AppError::Unauthorized("invalid_payload_encoding"))?;
        let claims: PluginClaims = serde_json::from_slice(&payload_bytes)
            .map_err(|_| AppError::Unauthorized("invalid_claims"))?;

        if claims.iss != EXPECTED_ISS {
            return Err(AppError::Unauthorized("invalid_iss"));
        }
        if claims.aud != self.expected_audience {
            return Err(AppError::Unauthorized("invalid_aud"));
        }
        if claims.sub.trim().is_empty() || claims.jti.trim().is_empty() {
            return Err(AppError::Unauthorized("missing_required_claim"));
        }

        // Temporal checks with leeway <= 60s.
        if now_unix > claims.exp.saturating_add(self.leeway_secs) {
            return Err(AppError::Unauthorized("token_expired"));
        }
        if now_unix.saturating_add(self.leeway_secs) < claims.nbf {
            return Err(AppError::Unauthorized("token_not_yet_valid"));
        }
        if now_unix.saturating_add(self.leeway_secs) < claims.iat {
            return Err(AppError::Unauthorized("token_issued_in_future"));
        }

        Ok(claims)
    }
}

fn is_safe_kid(kid: &str) -> bool {
    !kid.is_empty()
        && kid.len() <= 128
        && !kid.contains("..")
        && !kid.contains('/')
        && !kid.contains('\\')
        && !kid.contains('\0')
        && kid.bytes().all(|b| b.is_ascii_graphic())
}

/// Replay protection cache for `jti` on mutating endpoints (TM-19 / 1D-2).
pub struct JtiReplayCache {
    inner: RwLock<JtiCacheState>,
}

struct JtiCacheState {
    seen: HashMap<String, Instant>,
    order: VecDeque<(String, Instant)>,
}

impl Default for JtiReplayCache {
    fn default() -> Self {
        Self::new()
    }
}

impl JtiReplayCache {
    pub fn new() -> Self {
        Self {
            inner: RwLock::new(JtiCacheState {
                seen: HashMap::new(),
                order: VecDeque::new(),
            }),
        }
    }

    pub async fn check_and_record(&self, jti: &str) -> Result<(), AppError> {
        let now = Instant::now();
        let mut guard = self.inner.write().await;

        // Evict expired entries from the front.
        while let Some((oldest_key, ts)) = guard.order.front() {
            let ts = *ts;
            if now.duration_since(ts) > JTI_CACHE_TTL {
                let key = oldest_key.clone();
                guard.order.pop_front();
                if guard.seen.get(&key).is_some_and(|t| *t == ts) {
                    guard.seen.remove(&key);
                }
            } else {
                break;
            }
        }

        if let Some(prev) = guard.seen.get(jti) {
            if now.duration_since(*prev) <= JTI_CACHE_TTL {
                return Err(AppError::Conflict("jti_replayed"));
            }
        }

        if guard.seen.len() >= JTI_CACHE_MAX_ENTRIES {
            if let Some((evicted, _)) = guard.order.pop_front() {
                guard.seen.remove(&evicted);
            }
        }

        guard.seen.insert(jti.to_string(), now);
        guard.order.push_back((jti.to_string(), now));
        Ok(())
    }
}
