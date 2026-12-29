use crate::error::AppError;
use hmac::{Hmac, Mac};
use serde::Deserialize;
use sha2::Sha256;
use std::collections::{HashMap, VecDeque};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use subtle::ConstantTimeEq;
use tokio::sync::RwLock;

type HmacSha256 = Hmac<Sha256>;

pub const WEBHOOK_WINDOW_SECS: i64 = 300;
const DELIVERY_CACHE_MAX: usize = 10_000;
const DELIVERY_CACHE_TTL: Duration = Duration::from_secs(600);

#[derive(Debug, Deserialize)]
pub struct WebhookEnvelope {
    pub v: u8,
    pub id: String,
    #[serde(rename = "type")]
    pub event_type: String,
    pub occurred_at: String,
    pub plugin: String,
    pub data: serde_json::Value,
}

fn deserialize_null_default<'de, D, T>(deserializer: D) -> Result<T, D::Error>
where
    T: Default + Deserialize<'de>,
    D: serde::Deserializer<'de>,
{
    Ok(Option::<T>::deserialize(deserializer)?.unwrap_or_default())
}

#[derive(Debug, Deserialize)]
pub struct RunFinishedData {
    pub pipeline_id: String,
    #[serde(default, deserialize_with = "deserialize_null_default")]
    pub pipeline_name: String,
    pub run_id: String,
    #[serde(default, deserialize_with = "deserialize_null_default")]
    pub status: String,
    #[serde(default, deserialize_with = "deserialize_null_default")]
    pub revision: String,
    #[serde(default, deserialize_with = "deserialize_null_default")]
    pub duration_ms: u64,
}

/// Verifies `X-Wally-Signature: t=<unix>,v1=<hex>[,v1=<hex2>...]` using HMAC-SHA256
/// over `"<t>.<raw_body>"` with constant-time comparison and a 300-second window.
pub fn verify_webhook_signature(
    secret: &str,
    signature_header: &str,
    raw_body: &[u8],
) -> Result<i64, AppError> {
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0);
    verify_webhook_signature_at(secret, signature_header, raw_body, now)
}

pub fn verify_webhook_signature_at(
    secret: &str,
    signature_header: &str,
    raw_body: &[u8],
    now_unix: i64,
) -> Result<i64, AppError> {
    let mut timestamp: Option<i64> = None;
    let mut signatures: Vec<Vec<u8>> = Vec::new();

    for part in signature_header.split(',') {
        let trimmed = part.trim();
        if let Some(val) = trimmed.strip_prefix("t=") {
            if timestamp.is_some() {
                return Err(AppError::Unauthorized("duplicate_signature_timestamp"));
            }
            let parsed = val
                .parse::<i64>()
                .map_err(|_| AppError::Unauthorized("invalid_signature_timestamp"))?;
            timestamp = Some(parsed);
        } else if let Some(val) = trimmed.strip_prefix("v1=") {
            let decoded =
                hex::decode(val).map_err(|_| AppError::Unauthorized("invalid_signature_hex"))?;
            if decoded.len() == 32 {
                signatures.push(decoded);
            }
        }
    }

    let ts = timestamp.ok_or(AppError::Unauthorized("missing_signature_timestamp"))?;
    if signatures.is_empty() {
        return Err(AppError::Unauthorized("missing_signature_v1"));
    }

    if (now_unix - ts).abs() > WEBHOOK_WINDOW_SECS {
        return Err(AppError::Unauthorized("signature_timestamp_out_of_window"));
    }

    let mut mac = HmacSha256::new_from_slice(secret.as_bytes())
        .map_err(|_| AppError::ServiceUnavailable("invalid_webhook_secret"))?;
    mac.update(ts.to_string().as_bytes());
    mac.update(b".");
    mac.update(raw_body);
    let expected = mac.finalize().into_bytes();

    // Evaluate all v1 candidates in constant time (supports dual v1 during 24h rotation overlap).
    let mut matched = subtle::Choice::from(0u8);
    for candidate in &signatures {
        matched |= expected.as_slice().ct_eq(candidate.as_slice());
    }

    if bool::from(matched) {
        Ok(ts)
    } else {
        Err(AppError::Unauthorized("invalid_webhook_signature"))
    }
}

/// Bounded LRU-like delivery ID cache (10,000 entries / 10 min TTL) against webhook replay.
pub struct DeliveryLruCache {
    inner: RwLock<DeliveryCacheState>,
}

struct DeliveryCacheState {
    seen: HashMap<String, Instant>,
    order: VecDeque<(String, Instant)>,
}

impl Default for DeliveryLruCache {
    fn default() -> Self {
        Self::new()
    }
}

impl DeliveryLruCache {
    pub fn new() -> Self {
        Self {
            inner: RwLock::new(DeliveryCacheState {
                seen: HashMap::new(),
                order: VecDeque::new(),
            }),
        }
    }

    /// Returns `true` if this delivery ID is fresh and was recorded; `false` if duplicate.
    pub async fn record_if_fresh(&self, delivery_id: &str) -> bool {
        let now = Instant::now();
        let mut guard = self.inner.write().await;

        while let Some((oldest_key, ts)) = guard.order.front() {
            let ts = *ts;
            if now.duration_since(ts) > DELIVERY_CACHE_TTL {
                let key = oldest_key.clone();
                guard.order.pop_front();
                if guard.seen.get(&key).is_some_and(|t| *t == ts) {
                    guard.seen.remove(&key);
                }
            } else {
                break;
            }
        }

        if let Some(prev) = guard.seen.get(delivery_id) {
            if now.duration_since(*prev) <= DELIVERY_CACHE_TTL {
                return false;
            }
        }

        if guard.seen.len() >= DELIVERY_CACHE_MAX {
            if let Some((evicted, _)) = guard.order.pop_front() {
                guard.seen.remove(&evicted);
            }
        }

        guard.seen.insert(delivery_id.to_string(), now);
        guard.order.push_back((delivery_id.to_string(), now));
        true
    }
}
