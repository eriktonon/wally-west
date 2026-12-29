import Config

config :wally_west,
  start_http: false,
  scheduler_slots: 1,
  sandbox: :exec,
  tick_ms: 60_000,
  store_path: "tmp/wally_west_test.dets",
  integrations_store_path: "tmp/wally_integrations_test.dets",
  runners_store_path: "tmp/wally_runners_test.dets",
  templates_path: "tmp/wally_templates_test.json",
  retry_backoff: :zero,
  commit_status_backoff: :zero,
  scm_poll_enabled: false
