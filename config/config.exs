import Config

config :wally_west,
  env: config_env(),
  http_port: 8390,
  scheduler_slots: nil,
  sandbox: :exec,
  start_http: true,
  serve_ui: false,
  integrations_store_path: "tmp/wally-integrations.dets",
  runners_store_path: "tmp/wally-runners.dets"

import_config "#{config_env()}.exs"
