use cost_explorer_backend::config::Config;
use cost_explorer_backend::jwt::{JtiReplayCache, JwksCache, JwtVerifier};
use cost_explorer_backend::store::CostStore;
use cost_explorer_backend::wally_client::WallyClient;
use cost_explorer_backend::webhook::DeliveryLruCache;
use cost_explorer_backend::{build_router, AppState};
use std::net::SocketAddr;
use std::sync::Arc;
use tokio::net::TcpListener;
use tokio::signal;
use tracing_subscriber::EnvFilter;

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    tracing_subscriber::fmt()
        .with_env_filter(
            EnvFilter::try_from_default_env().unwrap_or_else(|_| EnvFilter::new("info")),
        )
        .init();

    let config = Config::from_env();
    tracing::info!(
        port = config.port,
        plugin_id = %config.plugin_id,
        wally_url = %config.wally_url,
        cost_per_minute = config.cost_per_minute,
        "Starting cost-explorer-backend"
    );

    let jwks = JwksCache::new(config.jwks_url())?;
    let jwt_verifier = JwtVerifier::new(config.expected_audience(), config.jwt_leeway_secs, jwks);
    let wally_client = WallyClient::new(
        config.wally_url.clone(),
        config.wally_plugin_key.clone(),
        config.obo_header_mode,
    )?;
    let store = CostStore::new(config.cost_per_minute);

    let state = Arc::new(AppState {
        config: config.clone(),
        jwt_verifier,
        jti_cache: JtiReplayCache::new(),
        delivery_cache: DeliveryLruCache::new(),
        store,
        wally_client,
    });

    let app = build_router(state);
    let addr = SocketAddr::from(([0, 0, 0, 0], config.port));
    let listener = TcpListener::bind(addr).await?;
    tracing::info!(%addr, "Listening for requests");

    axum::serve(listener, app)
        .with_graceful_shutdown(shutdown_signal())
        .await?;

    Ok(())
}

async fn shutdown_signal() {
    let ctrl_c = async {
        let _ = signal::ctrl_c().await;
    };

    #[cfg(unix)]
    let terminate = async {
        if let Ok(mut sig) = signal::unix::signal(signal::unix::SignalKind::terminate()) {
            sig.recv().await;
        }
    };

    #[cfg(not(unix))]
    let terminate = std::future::pending::<()>();

    tokio::select! {
        _ = ctrl_c => {},
        _ = terminate => {},
    }
    tracing::info!("Shutdown signal received");
}
