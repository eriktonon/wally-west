pub mod config;
pub mod error;
pub mod handlers;
pub mod jwt;
pub mod store;
pub mod wally_client;
pub mod webhook;

use axum::routing::{get, post};
use axum::Router;
use config::Config;
use jwt::{JtiReplayCache, JwtVerifier};
use std::sync::Arc;
use store::CostStore;
use tower_http::limit::RequestBodyLimitLayer;
use wally_client::WallyClient;
use webhook::DeliveryLruCache;

pub struct AppState {
    pub config: Config,
    pub jwt_verifier: JwtVerifier,
    pub jti_cache: JtiReplayCache,
    pub delivery_cache: DeliveryLruCache,
    pub store: CostStore,
    pub wally_client: WallyClient,
}

pub fn build_router(state: Arc<AppState>) -> Router {
    Router::new()
        .route("/healthz", get(handlers::healthz))
        .route("/v1/summary", get(handlers::get_summary))
        .route("/v1/cost", get(handlers::get_pipeline_cost))
        .route("/v1/cost/recalculate", post(handlers::recalculate_costs))
        .route("/webhooks/wally", post(handlers::receive_webhook))
        .layer(RequestBodyLimitLayer::new(64 * 1024))
        .with_state(state)
}
