use std::env;
use std::fmt;

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum OboHeaderMode {
    /// Contract §7.4 normative mode: sends the received gateway JWT in `X-Wally-On-Behalf-Of`.
    Jwt,
    /// Optional compatibility mode: sends only the `jti` claim in `X-Wally-On-Behalf-Of`.
    Jti,
}

impl fmt::Debug for OboHeaderMode {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Jwt => write!(f, "jwt"),
            Self::Jti => write!(f, "jti"),
        }
    }
}

#[derive(Clone)]
pub struct Config {
    pub port: u16,
    pub plugin_id: String,
    pub wally_url: String,
    pub wally_plugin_key: Option<String>,
    pub webhook_secret: Option<String>,
    pub cost_per_minute: f64,
    pub jwt_leeway_secs: i64,
    pub obo_header_mode: OboHeaderMode,
}

impl fmt::Debug for Config {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Config")
            .field("port", &self.port)
            .field("plugin_id", &self.plugin_id)
            .field("wally_url", &self.wally_url)
            .field(
                "wally_plugin_key",
                &self.wally_plugin_key.as_ref().map(|_| "[REDACTED]"),
            )
            .field(
                "webhook_secret",
                &self.webhook_secret.as_ref().map(|_| "[REDACTED]"),
            )
            .field("cost_per_minute", &self.cost_per_minute)
            .field("jwt_leeway_secs", &self.jwt_leeway_secs)
            .field("obo_header_mode", &self.obo_header_mode)
            .finish()
    }
}

impl Config {
    pub fn from_env() -> Self {
        let port = env::var("PORT")
            .ok()
            .and_then(|v| v.parse::<u16>().ok())
            .unwrap_or(8710);

        let plugin_id = env::var("PLUGIN_ID")
            .ok()
            .filter(|s| !s.trim().is_empty())
            .unwrap_or_else(|| "cost-explorer".to_string());

        let wally_url = env::var("WALLY_URL")
            .ok()
            .filter(|s| !s.trim().is_empty())
            .unwrap_or_else(|| "http://127.0.0.1:8080".to_string())
            .trim_end_matches('/')
            .to_string();

        let wally_plugin_key = env::var("WALLY_PLUGIN_KEY")
            .ok()
            .filter(|s| !s.trim().is_empty());

        let webhook_secret = env::var("WEBHOOK_SECRET")
            .ok()
            .filter(|s| !s.trim().is_empty());

        let cost_per_minute = env::var("COST_PER_MINUTE")
            .ok()
            .and_then(|v| v.parse::<f64>().ok())
            .filter(|v| v.is_finite() && *v >= 0.0)
            .unwrap_or(0.008);

        // Contract §6.1: leeway MUST be <= 60 seconds.
        let jwt_leeway_secs = env::var("JWT_LEEWAY_SECS")
            .ok()
            .and_then(|v| v.parse::<i64>().ok())
            .unwrap_or(30)
            .clamp(0, 60);

        let obo_header_mode = match env::var("OBO_HEADER_MODE")
            .ok()
            .map(|s| s.to_ascii_lowercase())
            .as_deref()
        {
            Some("jti") => OboHeaderMode::Jti,
            _ => OboHeaderMode::Jwt,
        };

        Self {
            port,
            plugin_id,
            wally_url,
            wally_plugin_key,
            webhook_secret,
            cost_per_minute,
            jwt_leeway_secs,
            obo_header_mode,
        }
    }

    pub fn expected_audience(&self) -> String {
        format!("plugin:{}", self.plugin_id)
    }

    pub fn jwks_url(&self) -> String {
        format!("{}/api/v1/x/.well-known/jwks.json", self.wally_url)
    }
}
