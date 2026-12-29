use crate::config::OboHeaderMode;
use crate::store::{calculate_cost_usd, RunCostRecord};
use reqwest::header::{HeaderMap, HeaderName, HeaderValue, AUTHORIZATION};
use serde::Deserialize;
use std::time::Duration;

#[derive(Debug, thiserror::Error)]
pub enum WallyClientError {
    #[error("wally plugin key is not configured")]
    NotConfigured,
    #[error("wally rejected request because OBO is required")]
    OboRequired,
    #[error("wally returned unexpected status {0}")]
    UnexpectedStatus(u16),
    #[error("wally request failed")]
    Transport,
}

#[derive(Clone)]
pub struct WallyClient {
    http: reqwest::Client,
    base_url: String,
    api_key: Option<String>,
    obo_mode: OboHeaderMode,
}

#[derive(Debug, Deserialize)]
struct WallyRunStep {
    duration_ms: Option<u64>,
}

#[derive(Debug, Deserialize)]
struct WallyRunItem {
    id: Option<String>,
    run_id: Option<String>,
    pipeline_id: Option<String>,
    pipeline_name: Option<String>,
    status: Option<String>,
    revision: Option<String>,
    duration_ms: Option<u64>,
    steps: Option<Vec<WallyRunStep>>,
    finished_at: Option<String>,
    created_at: Option<String>,
    inserted_at: Option<String>,
}

#[derive(Debug, Deserialize)]
#[serde(untagged)]
enum WallyRunsPayload {
    Data { data: Vec<WallyRunItem> },
    Wrapped { runs: Vec<WallyRunItem> },
    List(Vec<WallyRunItem>),
}

impl WallyClient {
    pub fn new(
        base_url: String,
        api_key: Option<String>,
        obo_mode: OboHeaderMode,
    ) -> Result<Self, reqwest::Error> {
        let http = reqwest::Client::builder()
            .timeout(Duration::from_secs(5))
            .connect_timeout(Duration::from_secs(2))
            .redirect(reqwest::redirect::Policy::none())
            .build()?;

        Ok(Self {
            http,
            base_url: base_url.trim_end_matches('/').to_string(),
            api_key,
            obo_mode,
        })
    }

    /// Calls Wally West's `/api/v1/runs?pipeline_id=...` using the plugin API key
    /// (`wally_plg_...`) and optional On-Behalf-Of delegation header.
    ///
    /// Security invariants (1D-5):
    /// - Never logs the API key, raw JWT, or `X-Wally-On-Behalf-Of` header.
    /// - Explicitly detects `403 obo_required`.
    pub async fn fetch_pipeline_runs(
        &self,
        pipeline_id: &str,
        obo_jwt: Option<&str>,
        obo_jti: Option<&str>,
        cost_per_minute: f64,
    ) -> Result<(String, Vec<RunCostRecord>), WallyClientError> {
        let Some(api_key) = self.api_key.as_deref() else {
            return Err(WallyClientError::NotConfigured);
        };

        let mut headers = HeaderMap::new();
        let auth_val = HeaderValue::from_str(&format!("Bearer {api_key}"))
            .map_err(|_| WallyClientError::Transport)?;
        headers.insert(AUTHORIZATION, auth_val);

        let obo_value = match self.obo_mode {
            OboHeaderMode::Jwt => obo_jwt,
            OboHeaderMode::Jti => obo_jti,
        };
        if let Some(obo) = obo_value {
            let name = HeaderName::from_static("x-wally-on-behalf-of");
            if let Ok(val) = HeaderValue::from_str(obo) {
                headers.insert(name, val);
            }
        }

        let url = format!("{}/api/v1/runs", self.base_url);
        let resp = self
            .http
            .get(&url)
            .query(&[("pipeline_id", pipeline_id)])
            .headers(headers)
            .send()
            .await
            .map_err(|_| WallyClientError::Transport)?;

        let status = resp.status().as_u16();
        if status == 403 {
            let body = resp.text().await.unwrap_or_default();
            if body.contains("obo_required") {
                tracing::warn!("Wally API rejected call with 403 obo_required");
                return Err(WallyClientError::OboRequired);
            }
            return Err(WallyClientError::UnexpectedStatus(status));
        }

        if !(200..300).contains(&status) {
            return Err(WallyClientError::UnexpectedStatus(status));
        }

        let payload: WallyRunsPayload =
            resp.json().await.map_err(|_| WallyClientError::Transport)?;
        let items = match payload {
            WallyRunsPayload::Data { data } => data,
            WallyRunsPayload::Wrapped { runs } => runs,
            WallyRunsPayload::List(v) => v,
        };

        let mut pipeline_name = pipeline_id.to_string();
        let mut records = Vec::with_capacity(items.len());

        for item in items {
            if let Some(ref pid) = item.pipeline_id {
                if pid != pipeline_id {
                    continue;
                }
            }
            if let Some(ref pname) = item.pipeline_name {
                if !pname.is_empty() {
                    pipeline_name = pname.clone();
                }
            }
            let duration_ms = item.duration_ms.unwrap_or_else(|| {
                item.steps
                    .as_deref()
                    .map(|steps| {
                        steps
                            .iter()
                            .filter_map(|s| s.duration_ms)
                            .fold(0u64, u64::saturating_add)
                    })
                    .unwrap_or(0)
            });
            records.push(RunCostRecord {
                pipeline_id: pipeline_id.to_string(),
                pipeline_name: pipeline_name.clone(),
                run_id: item
                    .run_id
                    .or(item.id)
                    .unwrap_or_else(|| "unknown".to_string()),
                status: item.status.unwrap_or_else(|| "unknown".to_string()),
                revision: item.revision.unwrap_or_default(),
                duration_ms,
                estimated_cost_usd: calculate_cost_usd(duration_ms, cost_per_minute),
                occurred_at: item
                    .finished_at
                    .or(item.created_at)
                    .or(item.inserted_at)
                    .unwrap_or_default(),
            });
        }

        Ok((pipeline_name, records))
    }
}
