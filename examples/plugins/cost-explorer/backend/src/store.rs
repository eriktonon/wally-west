use serde::Serialize;
use std::collections::HashMap;
use tokio::sync::RwLock;

#[derive(Debug, Clone, Serialize)]
pub struct RunCostRecord {
    pub pipeline_id: String,
    pub pipeline_name: String,
    pub run_id: String,
    pub status: String,
    pub revision: String,
    pub duration_ms: u64,
    pub estimated_cost_usd: f64,
    pub occurred_at: String,
}

#[derive(Debug, Clone, Serialize)]
pub struct PipelineCostSummary {
    pub pipeline_id: String,
    pub pipeline_name: String,
    pub run_count: usize,
    pub total_duration_ms: u64,
    pub total_cost_usd: f64,
}

#[derive(Debug, Clone, Serialize)]
pub struct SummaryResponse {
    pub source: &'static str,
    pub authenticated_user: bool,
    pub cost_per_minute: f64,
    pub total_runs: usize,
    pub total_duration_ms: u64,
    pub total_cost_usd: f64,
    pub pipelines: Vec<PipelineCostSummary>,
}

#[derive(Debug, Clone, Serialize)]
pub struct PipelineCostResponse {
    pub source: &'static str,
    pub authenticated_user: bool,
    pub pipeline_id: String,
    pub pipeline_name: String,
    pub cost_per_minute: f64,
    pub run_count: usize,
    pub total_duration_ms: u64,
    pub total_cost_usd: f64,
    pub runs: Vec<RunCostRecord>,
}

pub fn calculate_cost_usd(duration_ms: u64, cost_per_minute: f64) -> f64 {
    let minutes = (duration_ms as f64) / 60_000.0;
    let raw = minutes * cost_per_minute;
    (raw * 100_000.0).round() / 100_000.0
}

pub struct CostStore {
    runs_by_pipeline: RwLock<HashMap<String, Vec<RunCostRecord>>>,
    cost_per_minute: f64,
}

pub struct NewRunInput {
    pub pipeline_id: String,
    pub pipeline_name: String,
    pub run_id: String,
    pub status: String,
    pub revision: String,
    pub duration_ms: u64,
    pub occurred_at: String,
}

impl CostStore {
    pub fn new(cost_per_minute: f64) -> Self {
        Self {
            runs_by_pipeline: RwLock::new(HashMap::new()),
            cost_per_minute,
        }
    }

    pub fn cost_per_minute(&self) -> f64 {
        self.cost_per_minute
    }

    /// Records a finished run. Ignores duplicate `run_id` within the same pipeline.
    pub async fn record_run(&self, input: NewRunInput) -> RunCostRecord {
        let pipeline_id = input.pipeline_id;
        let run_id = input.run_id;
        let record = RunCostRecord {
            pipeline_id: pipeline_id.clone(),
            pipeline_name: input.pipeline_name,
            run_id: run_id.clone(),
            status: input.status,
            revision: input.revision,
            duration_ms: input.duration_ms,
            estimated_cost_usd: calculate_cost_usd(input.duration_ms, self.cost_per_minute),
            occurred_at: input.occurred_at,
        };

        let mut map = self.runs_by_pipeline.write().await;
        let entry = map.entry(pipeline_id).or_default();
        if let Some(existing) = entry.iter_mut().find(|r| r.run_id == run_id) {
            *existing = record.clone();
        } else {
            entry.push(record.clone());
            // Keep memory bounded to last 500 runs per pipeline.
            if entry.len() > 500 {
                let excess = entry.len() - 500;
                entry.drain(0..excess);
            }
        }
        record
    }

    pub async fn recalculate_all(&self) -> usize {
        let mut map = self.runs_by_pipeline.write().await;
        let mut updated = 0usize;
        for runs in map.values_mut() {
            for run in runs.iter_mut() {
                run.estimated_cost_usd = calculate_cost_usd(run.duration_ms, self.cost_per_minute);
                updated += 1;
            }
        }
        updated
    }

    pub async fn summary(&self, authenticated_user: bool) -> SummaryResponse {
        let map = self.runs_by_pipeline.read().await;
        if map.is_empty() {
            return self.demo_summary(authenticated_user);
        }

        let mut pipelines = Vec::with_capacity(map.len());
        let mut total_runs = 0usize;
        let mut total_duration_ms = 0u64;
        let mut total_cost_usd = 0.0f64;

        for (pipeline_id, runs) in map.iter() {
            let pipeline_name = runs
                .last()
                .map(|r| r.pipeline_name.clone())
                .unwrap_or_else(|| pipeline_id.clone());
            let run_count = runs.len();
            let dur: u64 = runs.iter().map(|r| r.duration_ms).sum();
            let cost: f64 = runs.iter().map(|r| r.estimated_cost_usd).sum();
            let cost_rounded = (cost * 100_000.0).round() / 100_000.0;

            total_runs += run_count;
            total_duration_ms = total_duration_ms.saturating_add(dur);
            total_cost_usd += cost_rounded;

            pipelines.push(PipelineCostSummary {
                pipeline_id: pipeline_id.clone(),
                pipeline_name,
                run_count,
                total_duration_ms: dur,
                total_cost_usd: cost_rounded,
            });
        }

        pipelines.sort_by(|a, b| a.pipeline_id.cmp(&b.pipeline_id));

        SummaryResponse {
            source: "webhook",
            authenticated_user,
            cost_per_minute: self.cost_per_minute,
            total_runs,
            total_duration_ms,
            total_cost_usd: (total_cost_usd * 100_000.0).round() / 100_000.0,
            pipelines,
        }
    }

    pub async fn pipeline_cost(
        &self,
        pipeline_id: &str,
        authenticated_user: bool,
        external_runs: Option<(String, Vec<RunCostRecord>)>,
    ) -> PipelineCostResponse {
        if let Some((pipeline_name, runs)) = external_runs {
            let total_duration_ms: u64 = runs.iter().map(|r| r.duration_ms).sum();
            let total_cost_usd: f64 = runs.iter().map(|r| r.estimated_cost_usd).sum();
            return PipelineCostResponse {
                source: "live",
                authenticated_user,
                pipeline_id: pipeline_id.to_string(),
                pipeline_name,
                cost_per_minute: self.cost_per_minute,
                run_count: runs.len(),
                total_duration_ms,
                total_cost_usd: (total_cost_usd * 100_000.0).round() / 100_000.0,
                runs,
            };
        }

        let map = self.runs_by_pipeline.read().await;
        if let Some(runs) = map.get(pipeline_id) {
            let pipeline_name = runs
                .last()
                .map(|r| r.pipeline_name.clone())
                .unwrap_or_else(|| pipeline_id.to_string());
            let total_duration_ms: u64 = runs.iter().map(|r| r.duration_ms).sum();
            let total_cost_usd: f64 = runs.iter().map(|r| r.estimated_cost_usd).sum();
            return PipelineCostResponse {
                source: "webhook",
                authenticated_user,
                pipeline_id: pipeline_id.to_string(),
                pipeline_name,
                cost_per_minute: self.cost_per_minute,
                run_count: runs.len(),
                total_duration_ms,
                total_cost_usd: (total_cost_usd * 100_000.0).round() / 100_000.0,
                runs: runs.clone(),
            };
        }

        self.demo_pipeline_cost(pipeline_id, authenticated_user)
    }

    fn demo_summary(&self, authenticated_user: bool) -> SummaryResponse {
        let samples = [
            ("payments-api", "Payments API CI", 4usize, 780_000u64),
            ("web-portal", "Web Portal Build", 3usize, 420_000u64),
            ("infra-deploy", "Infra Deploy", 2usize, 630_000u64),
        ];

        let mut pipelines = Vec::with_capacity(samples.len());
        let mut total_runs = 0usize;
        let mut total_duration_ms = 0u64;
        let mut total_cost_usd = 0.0f64;

        for (id, name, count, dur) in samples {
            let cost = calculate_cost_usd(dur, self.cost_per_minute);
            total_runs += count;
            total_duration_ms += dur;
            total_cost_usd += cost;
            pipelines.push(PipelineCostSummary {
                pipeline_id: id.to_string(),
                pipeline_name: name.to_string(),
                run_count: count,
                total_duration_ms: dur,
                total_cost_usd: cost,
            });
        }

        SummaryResponse {
            source: "demo",
            authenticated_user,
            cost_per_minute: self.cost_per_minute,
            total_runs,
            total_duration_ms,
            total_cost_usd: (total_cost_usd * 100_000.0).round() / 100_000.0,
            pipelines,
        }
    }

    fn demo_pipeline_cost(
        &self,
        pipeline_id: &str,
        authenticated_user: bool,
    ) -> PipelineCostResponse {
        // Deterministic seed derived from pipeline_id bytes so demo output is reproducible.
        let seed: u64 = pipeline_id.bytes().fold(17u64, |acc, b| {
            acc.wrapping_mul(31).wrapping_add(u64::from(b))
        });

        let specs = [
            (
                "run-1001",
                "succeeded",
                "a1b2c3d",
                120_000 + (seed % 90_000),
            ),
            (
                "run-1002",
                "succeeded",
                "e4f5a6b",
                180_000 + (seed.wrapping_mul(3) % 120_000),
            ),
            (
                "run-1003",
                "failed",
                "c7d8e9f",
                95_000 + (seed.wrapping_mul(7) % 60_000),
            ),
            (
                "run-1004",
                "succeeded",
                "1234abc",
                150_000 + (seed.wrapping_mul(11) % 80_000),
            ),
        ];

        let mut runs = Vec::with_capacity(specs.len());
        let mut total_duration_ms = 0u64;
        let mut total_cost_usd = 0.0f64;

        for (run_id, status, rev, dur) in specs {
            let cost = calculate_cost_usd(dur, self.cost_per_minute);
            total_duration_ms += dur;
            total_cost_usd += cost;
            runs.push(RunCostRecord {
                pipeline_id: pipeline_id.to_string(),
                pipeline_name: pipeline_id.to_string(),
                run_id: run_id.to_string(),
                status: status.to_string(),
                revision: rev.to_string(),
                duration_ms: dur,
                estimated_cost_usd: cost,
                occurred_at: "2026-01-01T00:00:00Z".to_string(),
            });
        }

        PipelineCostResponse {
            source: "demo",
            authenticated_user,
            pipeline_id: pipeline_id.to_string(),
            pipeline_name: pipeline_id.to_string(),
            cost_per_minute: self.cost_per_minute,
            run_count: runs.len(),
            total_duration_ms,
            total_cost_usd: (total_cost_usd * 100_000.0).round() / 100_000.0,
            runs,
        }
    }
}
