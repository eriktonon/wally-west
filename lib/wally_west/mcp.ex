defmodule WallyWest.Mcp do
  @moduledoc """
  Servidor Model Context Protocol (MCP) nativo embarcado no BEAM.
  Opera em transporte JSON-RPC 2.0 Streamable HTTP stateless (`POST /api/v1/mcp`),
  suportando negociação de protocolo `"2025-03-26"` (padrão) e `"2024-11-05"`,
  com governança runtime em 3 anéis (`WALLY_MCP_MODE`: `read_only < author_only < full`,
  trava `WALLY_MCP_MODE_LOCKED` e override persistido `{:system, :mcp_config}` no DETS).

  Garantias AppSec:
    - Zero acesso a valores secretos ou `sha256_prefix` (`wally_list_secret_names`
      projeta estritamente `["name", "type", "pipelines", "branches"]` filtrados por ACL).
    - `wally_diagnose_run` e `wally_list_runs` validam `WallyWest.Acl` com `404` anti-enumeração.
    - `wally_save_pipeline` exige anel `author_only|full`, `:pipelines_write`, guardas de ACL/upstream,
      bloqueio `409 GITOPS_READONLY` e trilha append-only em `WallyWest.Audit`.
    - `wally_trigger_run`, `wally_cancel_run` e `wally_decide_approval` exigem anel `full`,
      `Router.can_operate?/1`, `Acl.authorize_operate/2`, fixação da identidade real via
      `WallyWest.Gate.identity/1` (100% SoD `forbid_trigger_author` e `approval.roles`) e auditoria.
  """

  @pt_key {__MODULE__, :override}
  @allowed_modes ["full", "author_only", "read_only"]

  @default_protocol_version "2025-03-26"
  @supported_protocol_versions ["2025-03-26", "2024-11-05"]
  @max_batch_size 64
  @default_diag_log_bytes 8_192
  @max_diag_log_bytes 65_536

  def supported_protocol_versions, do: @supported_protocol_versions
  def allowed_modes, do: @allowed_modes

  # --- Runtime Mode Governance (WALLY_MCP_MODE + WALLY_MCP_MODE_LOCKED + DETS) ---

  def put_cached_override(value) when is_nil(value) or is_map(value) do
    if :persistent_term.get(@pt_key, :unset) != value do
      :persistent_term.put(@pt_key, value)
    end

    :ok
  end

  def cached_override do
    :persistent_term.get(@pt_key, nil)
  end

  def normalize_mode(raw) when is_binary(raw) do
    cleaned = raw |> String.trim() |> String.downcase()
    if cleaned in @allowed_modes, do: {:ok, cleaned}, else: {:error, :invalid_mcp_mode}
  end

  def normalize_mode(_), do: {:error, :invalid_mcp_mode}

  def current_mode(env \\ System.get_env()) when is_map(env) do
    resolve_state(env).mode
  end

  def resolve_state(env \\ System.get_env()) when is_map(env) do
    locked? = truthy_env?(Map.get(env, "WALLY_MCP_MODE_LOCKED"))
    override = cached_override()

    cond do
      locked? ->
        mode = parse_env_mode(Map.get(env, "WALLY_MCP_MODE")) || app_mode() || "full"

        %{
          mode: mode,
          source: "env_locked",
          locked: true,
          updated_at: nil
        }

      is_map(override) and Map.get(override, :mode) in @allowed_modes ->
        %{
          mode: Map.get(override, :mode),
          source: "ui_override",
          locked: false,
          updated_at: format_updated_at(Map.get(override, :updated_at))
        }

      not is_nil(parse_env_mode(Map.get(env, "WALLY_MCP_MODE"))) ->
        %{
          mode: parse_env_mode(Map.get(env, "WALLY_MCP_MODE")),
          source: "env_default",
          locked: false,
          updated_at: nil
        }

      true ->
        %{
          mode: app_mode() || "full",
          source: "default",
          locked: false,
          updated_at: nil
        }
    end
  end

  def mode_allows?(active_mode, min_mode)
      when active_mode in @allowed_modes and min_mode in @allowed_modes do
    mode_rank(active_mode) >= mode_rank(min_mode)
  end

  def mode_allows?(_, _), do: false

  defp mode_rank("read_only"), do: 1
  defp mode_rank("author_only"), do: 2
  defp mode_rank("full"), do: 3

  def config_payload(opts \\ []) do
    env = Keyword.get(opts, :env, System.get_env())
    st = resolve_state(env)

    gov_tools =
      Enum.map(tool_definitions(), fn spec ->
        min_mode = spec.min_mode

        %{
          "name" => spec.tool["name"],
          "description" => spec.tool["description"],
          "min_mode" => min_mode,
          "read_only" => min_mode == "read_only",
          "enabled" => mode_allows?(st.mode, min_mode)
        }
      end)

    %{
      "mode" => st.mode,
      "available_modes" => @allowed_modes,
      "source" => st.source,
      "locked" => st.locked,
      "locked_by_env" => st.locked,
      "updated_at" => st.updated_at,
      "endpoint" => "/api/v1/mcp",
      "transport" => "streamable-http",
      "protocol_versions" => @supported_protocol_versions,
      "tools_total" => length(gov_tools),
      "tools_enabled_count" => Enum.count(gov_tools, &(&1["enabled"] == true)),
      "tools" => gov_tools,
      "resources_count" => length(resources_catalog()),
      "prompts_count" => length(prompts_catalog())
    }
  end

  def put_config(attrs, opts \\ [], actor \\ "system")

  def put_config(attrs, opts, actor) when is_map(attrs) and not is_struct(attrs) do
    env = Keyword.get(opts, :env, System.get_env())
    st = resolve_state(env)

    if st.locked do
      {:error, :mcp_mode_locked_by_env}
    else
      raw_mode = Map.get(attrs, "mode", Map.get(attrs, :mode))

      case normalize_mode(raw_mode) do
        {:ok, next_mode} ->
          before_payload = config_payload(env: env)
          {:ok, _} = WallyWest.Integrations.put_system_mcp_override(next_mode)
          after_payload = config_payload(env: env)

          WallyWest.Audit.record(
            actor,
            "mcp_config.put",
            "mcp",
            "primary",
            WallyWest.Audit.public_hash(before_payload),
            WallyWest.Audit.public_hash(after_payload)
          )

          WallyWest.Events.broadcast("mcp_config_updated", after_payload)
          {:ok, after_payload}

        {:error, _} = err ->
          err
      end
    end
  end

  def put_config(_, _, _), do: {:error, :invalid_mcp_mode}

  defp parse_env_mode(raw) when is_binary(raw) do
    case normalize_mode(raw) do
      {:ok, m} -> m
      _ -> nil
    end
  end

  defp parse_env_mode(_), do: nil

  defp app_mode do
    case Application.get_env(:wally_west, :mcp_mode) do
      m when is_binary(m) -> parse_env_mode(m)
      _ -> nil
    end
  end

  defp truthy_env?(raw) when is_binary(raw) do
    String.downcase(String.trim(raw)) in ["true", "1", "yes"]
  end

  defp truthy_env?(_), do: false

  defp format_updated_at(%DateTime{} = dt) do
    dt |> DateTime.truncate(:second) |> DateTime.to_iso8601()
  end

  defp format_updated_at(bin) when is_binary(bin), do: bin
  defp format_updated_at(_), do: nil

  def info_payload do
    %{
      "error" => "METHOD_NOT_ALLOWED",
      "detail" =>
        "Use POST /api/v1/mcp com mensagens JSON-RPC 2.0 (transporte Streamable HTTP stateless).",
      "mcp" => %{
        "server" => "wally-west",
        "version" => WallyWest.version(),
        "mode" => current_mode(),
        "transport" => "streamable-http",
        "protocol_versions" => @supported_protocol_versions
      }
    }
  end

  def parse_error_response do
    rpc_error(nil, -32_700, "Parse error")
  end

  @doc """
  Converte eventos internos do barramento (`"run_updated"` e `"job_updated"`) em notificações
  JSON-RPC 2.0 MCP prontas para streaming SSE em `GET /api/v1/mcp` (`Accept: text/event-stream`).
  Retorna um mapa JSON-RPC 2.0 sem `"id"` ou `nil` para eventos que não geram notificação MCP.
  """
  def sse_notification_for_event("run_updated", payload) when is_map(payload) do
    if flex_get(payload, :rule) == true do
      nil
    else
      run_id =
        flex_get(payload, :id) || flex_get(payload, :trigger_id) || flex_get(payload, :run_id)

      if is_binary(run_id) and run_id != "" do
        %{
          "jsonrpc" => "2.0",
          "method" => "notifications/wally/run_status",
          "params" => %{
            "event" => "run_updated",
            "run_id" => run_id,
            "pipeline_id" => flex_get(payload, :pipeline_id),
            "pipeline_name" => flex_get(payload, :pipeline_name),
            "workspace_id" => flex_get(payload, :workspace_id) || "default",
            "status" => flex_get(payload, :status),
            "kind" => flex_get(payload, :kind),
            "revision" => flex_get(payload, :revision),
            "duration_ms" => flex_get(payload, :duration_ms)
          }
        }
      else
        nil
      end
    end
  end

  def sse_notification_for_event("job_updated", payload) when is_map(payload) do
    status = flex_get(payload, :status)
    job_id = flex_get(payload, :id) || flex_get(payload, :job_id)
    run_id = flex_get(payload, :trigger_id) || flex_get(payload, :run_id)
    pipeline_id = flex_get(payload, :pipeline_id)
    step_key = flex_get(payload, :step_key)
    step_name = flex_get(payload, :step_name) || flex_get(payload, :name) || step_key
    workspace_id = flex_get(payload, :workspace_id) || "default"

    cond do
      not is_binary(job_id) or job_id == "" ->
        nil

      status == "waiting_approval" ->
        %{
          "jsonrpc" => "2.0",
          "method" => "notifications/wally/gate_waiting",
          "params" => %{
            "event" => "job_updated",
            "job_id" => job_id,
            "run_id" => run_id,
            "pipeline_id" => pipeline_id,
            "workspace_id" => workspace_id,
            "step_key" => step_key,
            "step_name" => step_name,
            "environment" => flex_get(payload, :environment),
            "status" => "waiting_approval",
            "approval" => WallyWest.Contract.to_json(flex_get(payload, :approval))
          }
        }

      status in ["failed", "succeeded", "cancelled"] ->
        %{
          "jsonrpc" => "2.0",
          "method" => "notifications/wally/run_status",
          "params" => %{
            "event" => "job_updated",
            "job_id" => job_id,
            "run_id" => run_id,
            "pipeline_id" => pipeline_id,
            "workspace_id" => workspace_id,
            "step_key" => step_key,
            "step_name" => step_name,
            "status" => status,
            "exit_code" => flex_get(payload, :exit_code),
            "error" => flex_get(payload, :error)
          }
        }

      true ->
        nil
    end
  end

  def sse_notification_for_event(_event_type, _payload), do: nil

  @doc """
  Serializa um envelope JSON-RPC 2.0 MCP no formato Server-Sent Events (`event: message`).
  """
  def encode_sse_frame(rpc_envelope) when is_map(rpc_envelope) do
    "event: message\ndata: " <> Jason.encode!(rpc_envelope) <> "\n\n"
  end

  defp flex_get(map, atom_key) when is_map(map) and is_atom(atom_key) do
    case Map.fetch(map, atom_key) do
      {:ok, val} -> val
      :error -> Map.get(map, Atom.to_string(atom_key))
    end
  end

  @doc """
  Processa um payload JSON-RPC 2.0 unitário ou batch (`%{"_json" => [...]}` ou lista)
  sob o contexto autenticado `ctx`.
  Retorna `{:reply, payload}` (HTTP 200) ou `:notification` (HTTP 202 sem corpo).
  """
  def handle(%{"_json" => batch}, ctx) do
    handle_batch(batch, ctx)
  end

  def handle(batch, ctx) when is_list(batch) do
    handle_batch(batch, ctx)
  end

  def handle(msg, ctx) when is_map(msg) and not is_struct(msg) do
    handle_single(msg, ctx)
  end

  def handle(_other, _ctx) do
    {:reply, invalid_request(nil)}
  end

  defp handle_batch([], _ctx) do
    {:reply, invalid_request(nil, "Empty JSON-RPC batch")}
  end

  defp handle_batch(batch, _ctx) when is_list(batch) and length(batch) > @max_batch_size do
    {:reply, invalid_request(nil, "JSON-RPC batch exceeds maximum size of #{@max_batch_size}")}
  end

  defp handle_batch(batch, ctx) when is_list(batch) do
    responses =
      Enum.flat_map(batch, fn item ->
        case handle_single(item, ctx) do
          {:reply, resp} -> [resp]
          :notification -> []
        end
      end)

    if responses == [] do
      :notification
    else
      {:reply, responses}
    end
  end

  defp handle_batch(_other, _ctx) do
    {:reply, invalid_request(nil)}
  end

  defp handle_single(msg, ctx) when is_map(msg) and not is_struct(msg) do
    jsonrpc = Map.get(msg, "jsonrpc")
    method = Map.get(msg, "method")
    has_id? = Map.has_key?(msg, "id")
    id = Map.get(msg, "id")
    has_params? = Map.has_key?(msg, "params")
    raw_params = Map.get(msg, "params")

    cond do
      jsonrpc != "2.0" or not is_binary(method) or String.trim(method) == "" ->
        safe_id = if has_id? and valid_rpc_id?(id), do: id, else: nil
        {:reply, invalid_request(safe_id)}

      has_id? and not valid_rpc_id?(id) ->
        {:reply, invalid_request(nil, "Invalid JSON-RPC id")}

      has_params? and not valid_rpc_params?(raw_params) ->
        if has_id? do
          {:reply, rpc_error(id, -32_602, "Invalid params")}
        else
          :notification
        end

      not has_id? ->
        _ = handle_notification(method, normalize_params(raw_params), ctx)
        :notification

      true ->
        case dispatch_method(method, normalize_params(raw_params), ctx) do
          {:ok, result} ->
            {:reply, %{"jsonrpc" => "2.0", "id" => id, "result" => result}}

          {:rpc_error, code, message} ->
            {:reply, rpc_error(id, code, message)}
        end
    end
  end

  defp handle_single(_other, _ctx) do
    {:reply, invalid_request(nil)}
  end

  defp valid_rpc_id?(nil), do: true
  defp valid_rpc_id?(id) when is_binary(id) or is_integer(id) or is_float(id), do: true
  defp valid_rpc_id?(_), do: false

  defp valid_rpc_params?(nil), do: true
  defp valid_rpc_params?(p) when is_map(p) and not is_struct(p), do: true
  defp valid_rpc_params?(p) when is_list(p), do: true
  defp valid_rpc_params?(_), do: false

  defp normalize_params(p) when is_map(p) and not is_struct(p), do: p
  defp normalize_params(_), do: %{}

  defp handle_notification(_method, _params, _ctx), do: :ok

  # --- Method Dispatcher ---

  defp dispatch_method("initialize", params, _ctx) do
    requested = Map.get(params, "protocolVersion")

    negotiated =
      if requested in @supported_protocol_versions do
        requested
      else
        @default_protocol_version
      end

    {:ok,
     %{
       "protocolVersion" => negotiated,
       "capabilities" => %{
         "tools" => %{"listChanged" => false},
         "resources" => %{"subscribe" => false, "listChanged" => false},
         "prompts" => %{"listChanged" => false}
       },
       "serverInfo" => %{
         "name" => "wally-west",
         "version" => WallyWest.version()
       },
       "instructions" =>
         "Wally West Zero-SQL CI/CD Engine MCP Server (active mode: #{current_mode()}). Use wally_list_plugins and wally_list_marketplace for typed step plugins (WALLY_INPUT_*), validate with wally_lint_pipeline before wally_save_pipeline, inspect live fleet/runs via wally_system_status, wally_list_pipelines, wally_list_runs, and wally_diagnose_run, and operate runs/gates via wally_trigger_run, wally_cancel_run, and wally_decide_approval (subject to WALLY_MCP_MODE and RBAC/SoD)."
     }}
  end

  defp dispatch_method("notifications/initialized", _params, _ctx) do
    {:ok, %{"ok" => true}}
  end

  defp dispatch_method("ping", _params, _ctx) do
    {:ok, %{}}
  end

  defp dispatch_method("tools/list", _params, _ctx) do
    {:ok, %{"tools" => tools_catalog()}}
  end

  defp dispatch_method("tools/call", params, ctx) do
    tool_name = Map.get(params, "name")
    has_args? = Map.has_key?(params, "arguments")
    raw_args = Map.get(params, "arguments")

    cond do
      not is_binary(tool_name) or String.trim(tool_name) == "" ->
        {:rpc_error, -32_602, "Missing or invalid tool name"}

      has_args? and not is_nil(raw_args) and (not is_map(raw_args) or is_struct(raw_args)) ->
        {:rpc_error, -32_602, "Tool arguments must be an object"}

      true ->
        call_tool(String.trim(tool_name), raw_args || %{}, ctx)
    end
  end

  defp dispatch_method("resources/list", _params, _ctx) do
    {:ok, %{"resources" => resources_catalog()}}
  end

  defp dispatch_method("resources/templates/list", _params, _ctx) do
    {:ok, %{"resourceTemplates" => resource_templates_catalog()}}
  end

  defp dispatch_method("resources/read", params, _ctx) do
    case Map.get(params, "uri") do
      uri when is_binary(uri) and uri != "" ->
        read_resource(String.trim(uri))

      _ ->
        {:rpc_error, -32_602, "Missing or invalid resource uri"}
    end
  end

  defp dispatch_method("prompts/list", _params, _ctx) do
    {:ok, %{"prompts" => prompts_catalog()}}
  end

  defp dispatch_method("prompts/get", params, _ctx) do
    name = Map.get(params, "name")
    raw_args = Map.get(params, "arguments")

    cond do
      not is_binary(name) or String.trim(name) == "" ->
        {:rpc_error, -32_602, "Missing or invalid prompt name"}

      not is_nil(raw_args) and (not is_map(raw_args) or is_struct(raw_args)) ->
        {:rpc_error, -32_602, "Prompt arguments must be an object"}

      true ->
        get_prompt(String.trim(name), raw_args || %{})
    end
  end

  defp dispatch_method(other, _params, _ctx) do
    {:rpc_error, -32_601, "Method not found: #{other}"}
  end

  # --- 14 Official MCP Tools (1..8 Original + 9..14 Operational/Observability) ---

  def tools_catalog do
    Enum.map(tool_definitions(), fn spec ->
      Map.take(spec.tool, ["name", "description", "annotations", "inputSchema"])
    end)
  end

  defp tool_definitions do
    [
      # 1
      %{
        min_mode: "read_only",
        tool: %{
          "name" => "wally_get_schema",
          "description" =>
            "Retorna o JSON Schema Draft 2020-12 oficial de pipelines .wally.json do Wally West.",
          "annotations" => %{"readOnlyHint" => true, "idempotentHint" => true},
          "inputSchema" => %{
            "type" => "object",
            "properties" => %{},
            "additionalProperties" => false
          }
        }
      },
      # 2
      %{
        min_mode: "read_only",
        tool: %{
          "name" => "wally_lint_pipeline",
          "description" =>
            "Valida uma definição de pipeline (objeto JSON ou string JSON/JSONC) verificando contrato, DAG, limites, templates/plugins uses e inputs tipados.",
          "annotations" => %{"readOnlyHint" => true, "idempotentHint" => true},
          "inputSchema" => %{
            "type" => "object",
            "properties" => %{
              "pipeline" => %{
                "type" => ["object", "string"],
                "description" => "Objeto da pipeline ou string JSON/JSONC do arquivo .wally.json."
              },
              "content" => %{
                "type" => "string",
                "description" => "Alias opcional contendo o texto JSON/JSONC da pipeline."
              }
            }
          }
        }
      },
      # 3
      %{
        min_mode: "read_only",
        tool: %{
          "name" => "wally_list_plugins",
          "description" =>
            "Lista os Step Plugins tipados (built-in curados e customizados) disponíveis para uso via 'uses: <nome>@<versao>' com inputs WALLY_INPUT_*.",
          "annotations" => %{"readOnlyHint" => true, "idempotentHint" => true},
          "inputSchema" => %{
            "type" => "object",
            "properties" => %{
              "category" => %{
                "type" => "string",
                "description" =>
                  "Filtro opcional por categoria (secops, containers, cloud-aws, cloud-azure, ci-lang, custom)."
              },
              "source" => %{
                "type" => "string",
                "enum" => ["all", "builtin", "custom"],
                "default" => "all"
              }
            },
            "additionalProperties" => false
          }
        }
      },
      # 4
      %{
        min_mode: "read_only",
        tool: %{
          "name" => "wally_list_marketplace",
          "description" =>
            "Lista os blueprints oficiais bilíngues (pt-BR e en) do Marketplace de Pipelines do Wally West.",
          "annotations" => %{"readOnlyHint" => true, "idempotentHint" => true},
          "inputSchema" => %{
            "type" => "object",
            "properties" => %{
              "lang" => %{
                "type" => "string",
                "enum" => ["pt-BR", "en"],
                "default" => "pt-BR"
              },
              "category" => %{
                "type" => "string",
                "description" =>
                  "Filtro opcional por categoria (cloud-aws, cloud-azure, ci-lang, secops)."
              },
              "q" => %{
                "type" => "string",
                "description" => "Busca textual livre por slug, título, tags ou plugins."
              }
            },
            "additionalProperties" => false
          }
        }
      },
      # 5
      %{
        min_mode: "read_only",
        tool: %{
          "name" => "wally_get_marketplace_blueprint",
          "description" =>
            "Retorna o blueprint completo (.wally.json pronto para uso) do Marketplace Oficial pelo slug.",
          "annotations" => %{"readOnlyHint" => true, "idempotentHint" => true},
          "inputSchema" => %{
            "type" => "object",
            "required" => ["slug"],
            "properties" => %{
              "slug" => %{"type" => "string"},
              "lang" => %{
                "type" => "string",
                "enum" => ["pt-BR", "en"],
                "default" => "pt-BR"
              }
            },
            "additionalProperties" => false
          }
        }
      },
      # 6
      %{
        min_mode: "read_only",
        tool: %{
          "name" => "wally_list_secret_names",
          "description" =>
            "Lista apenas metadados públicos não sensíveis (name, type, pipelines, branches) dos segredos visíveis ao contexto RBAC/ACL atual, sem jamais expor valores ou hashes.",
          "annotations" => %{"readOnlyHint" => true, "idempotentHint" => true},
          "inputSchema" => %{
            "type" => "object",
            "properties" => %{
              "pipeline_id" => %{
                "type" => "string",
                "description" => "Filtro opcional por ID ou nome de pipeline visível ao chamador."
              }
            },
            "additionalProperties" => false
          }
        }
      },
      # 7
      %{
        min_mode: "read_only",
        tool: %{
          "name" => "wally_diagnose_run",
          "description" =>
            "Inspeciona uma execução (run) autorizada pela ACL, correlacionando status da DAG, casos JUnit falhos, códigos de saída, caudas de log redatadas e dicas de causa-raiz.",
          "annotations" => %{"readOnlyHint" => true, "idempotentHint" => true},
          "inputSchema" => %{
            "type" => "object",
            "required" => ["run_id"],
            "properties" => %{
              "run_id" => %{"type" => "string"},
              "max_log_bytes" => %{
                "type" => "integer",
                "minimum" => 512,
                "maximum" => @max_diag_log_bytes,
                "default" => @default_diag_log_bytes
              }
            },
            "additionalProperties" => false
          }
        }
      },
      # 8
      %{
        min_mode: "author_only",
        tool: %{
          "name" => "wally_save_pipeline",
          "description" =>
            "Cria ou atualiza uma pipeline no Wally West exigindo modo author_only|full, permissão pipelines_write, guardas de ACL/upstream, proteção 409 GITOPS_READONLY e registro em WallyWest.Audit.",
          "annotations" => %{
            "readOnlyHint" => false,
            "destructiveHint" => false,
            "idempotentHint" => false
          },
          "inputSchema" => %{
            "type" => "object",
            "required" => ["pipeline"],
            "properties" => %{
              "id" => %{
                "type" => "string",
                "description" =>
                  "ID de pipeline existente para atualizar (PUT). Omita para criar nova pipeline."
              },
              "upsert" => %{
                "type" => "boolean",
                "default" => false,
                "description" =>
                  "Quando true e 'id' for omitido, atualiza pipeline visível de mesmo nome caso já exista."
              },
              "pipeline" => %{
                "type" => ["object", "string"],
                "description" => "Objeto da pipeline ou string JSON/JSONC válida."
              }
            },
            "additionalProperties" => false
          }
        }
      },
      # 9
      %{
        min_mode: "read_only",
        tool: %{
          "name" => "wally_system_status",
          "description" =>
            "Inspeciona liveness, readiness, saúde DETS, slots da frota de runners e modo operacional ativo do servidor MCP.",
          "annotations" => %{"readOnlyHint" => true, "idempotentHint" => true},
          "inputSchema" => %{
            "type" => "object",
            "properties" => %{},
            "additionalProperties" => false
          }
        }
      },
      # 10
      %{
        min_mode: "read_only",
        tool: %{
          "name" => "wally_list_pipelines",
          "description" =>
            "Lista as pipelines visíveis ao chamador pela ACL com filtros opcionais de origin (studio|git) e busca textual.",
          "annotations" => %{"readOnlyHint" => true, "idempotentHint" => true},
          "inputSchema" => %{
            "type" => "object",
            "properties" => %{
              "q" => %{
                "type" => "string",
                "description" => "Filtro opcional por ID, nome ou repositório."
              },
              "origin" => %{
                "type" => "string",
                "enum" => ["all", "studio", "git"],
                "default" => "all"
              },
              "limit" => %{
                "type" => "integer",
                "minimum" => 1,
                "maximum" => 200,
                "default" => 50
              }
            },
            "additionalProperties" => false
          }
        }
      },
      # 11
      %{
        min_mode: "read_only",
        tool: %{
          "name" => "wally_list_runs",
          "description" =>
            "Lista as execuções (runs) das pipelines visíveis pela ACL, recusando com 404 anti-enumeração quando pipeline_id estiver fora da ACL.",
          "annotations" => %{"readOnlyHint" => true, "idempotentHint" => true},
          "inputSchema" => %{
            "type" => "object",
            "properties" => %{
              "pipeline_id" => %{
                "type" => "string",
                "description" => "Filtro opcional por ID ou nome de pipeline visível."
              },
              "status" => %{
                "type" => "string",
                "description" =>
                  "Filtro opcional por status (queued, running, waiting_approval, succeeded, failed, cancelled)."
              },
              "limit" => %{
                "type" => "integer",
                "minimum" => 1,
                "maximum" => 100,
                "default" => 25
              }
            },
            "additionalProperties" => false
          }
        }
      },
      # 12
      %{
        min_mode: "full",
        tool: %{
          "name" => "wally_trigger_run",
          "description" =>
            "Dispara uma nova execução manual (run) de pipeline autorizada exigindo WALLY_MCP_MODE=full, permissão de operação, fixação da identidade real para SoD e registro em WallyWest.Audit.",
          "annotations" => %{
            "readOnlyHint" => false,
            "destructiveHint" => false,
            "idempotentHint" => false
          },
          "inputSchema" => %{
            "type" => "object",
            "required" => ["pipeline_id"],
            "properties" => %{
              "pipeline_id" => %{
                "type" => "string",
                "description" => "ID ou nome da pipeline a disparar."
              },
              "revision" => %{
                "type" => "string",
                "description" => "Branch, tag ou commit SHA opcional."
              },
              "env" => %{
                "type" => "object",
                "description" => "Variáveis de ambiente aditivas opcionais do disparo.",
                "additionalProperties" => %{"type" => "string"}
              },
              "parameters" => %{
                "type" => "object",
                "description" => "Parâmetros tipados opcionais declarados na pipeline."
              }
            },
            "additionalProperties" => false
          }
        }
      },
      # 13
      %{
        min_mode: "full",
        tool: %{
          "name" => "wally_cancel_run",
          "description" =>
            "Cancela uma execução (run) ativa autorizada exigindo WALLY_MCP_MODE=full, permissão de operação na ACL e registro em WallyWest.Audit.",
          "annotations" => %{
            "readOnlyHint" => false,
            "destructiveHint" => true,
            "idempotentHint" => false
          },
          "inputSchema" => %{
            "type" => "object",
            "required" => ["run_id"],
            "properties" => %{
              "run_id" => %{
                "type" => "string",
                "description" => "ID da run em andamento a cancelar."
              }
            },
            "additionalProperties" => false
          }
        }
      },
      # 14
      %{
        min_mode: "full",
        tool: %{
          "name" => "wally_decide_approval",
          "description" =>
            "Aprova ou rejeita um job em waiting_approval exigindo WALLY_MCP_MODE=full, ACL operate e aplicação integral do Gate SoD (forbid_trigger_author e approval.roles) com a identidade autenticada.",
          "annotations" => %{
            "readOnlyHint" => false,
            "destructiveHint" => false,
            "idempotentHint" => false
          },
          "inputSchema" => %{
            "type" => "object",
            "required" => ["job_id", "decision"],
            "properties" => %{
              "job_id" => %{
                "type" => "string",
                "description" => "ID do job em estado waiting_approval."
              },
              "decision" => %{
                "type" => "string",
                "enum" => ["approve", "reject"],
                "description" => "Decisão do gate manual: approve ou reject."
              },
              "note" => %{
                "type" => "string",
                "description" => "Justificativa opcional registrada no gate e na auditoria."
              }
            },
            "additionalProperties" => false
          }
        }
      },
      # 15
      %{
        min_mode: "read_only",
        tool: %{
          "name" => "wally_simulate_dag",
          "description" =>
            "Simula em modo dry-run (100% read-only, zero efeitos colaterais) a compilação da DAG, expansão strategy.matrix, ondas topológicas, caminho crítico P50/P95 por telemetria histórica, alertas de runs_on sem runner online e estimativa de custo FinOps.",
          "annotations" => %{"readOnlyHint" => true, "idempotentHint" => true},
          "inputSchema" => %{
            "type" => "object",
            "properties" => %{
              "content" => %{
                "type" => "string",
                "description" =>
                  "Texto JSON/JSONC de .wally.json a simular sem salvar nem disparar."
              },
              "pipeline" => %{
                "type" => ["object", "string"],
                "description" =>
                  "Alias opcional aceitando objeto ou string JSON/JSONC de pipeline."
              },
              "pipeline_id" => %{
                "type" => "string",
                "description" => "ID ou nome de pipeline existente visível na ACL para simular."
              },
              "runner_cost_per_minute_usd" => %{
                "type" => "number",
                "minimum" => 0,
                "default" => 0.008,
                "description" =>
                  "Tarifa estimada em USD por minuto de computação de runner (padrão 0.008)."
              },
              "workspace_id" => %{
                "type" => "string",
                "default" => "default",
                "description" =>
                  "Workspace alvo opcional para escopo da simulação (padrão default)."
              }
            },
            "additionalProperties" => false
          }
        }
      }
    ]
  end

  defp call_tool("wally_get_schema", _args, _ctx) do
    {:ok, tool_ok(WallyWest.Schema.pipeline_schema())}
  end

  defp call_tool("wally_lint_pipeline", args, _ctx) do
    candidate =
      cond do
        Map.has_key?(args, "pipeline") -> Map.get(args, "pipeline")
        Map.has_key?(args, "content") -> Map.get(args, "content")
        Map.has_key?(args, "steps") or Map.has_key?(args, "name") -> args
        true -> nil
      end

    if is_nil(candidate) do
      {:ok, tool_domain_error(422, :invalid_pipeline)}
    else
      case WallyWest.lint_pipeline(candidate) do
        {:ok, report} ->
          {:ok, tool_ok(report)}

        {:error, reason} ->
          {:ok,
           tool_ok(%{
             "valid" => false,
             "ok" => false,
             "error" => WallyWest.Contract.error_code(reason),
             "detail" => WallyWest.Contract.error_detail(reason)
           })}
      end
    end
  end

  defp call_tool("wally_list_plugins", args, _ctx) do
    items = WallyWest.list_plugins(args)
    {:ok, tool_ok(%{"data" => items, "count" => length(items)})}
  end

  defp call_tool("wally_list_marketplace", args, _ctx) do
    lang = WallyWest.Marketplace.normalize_lang(Map.get(args, "lang"))
    items = WallyWest.list_marketplace(args)
    {:ok, tool_ok(%{"data" => items, "count" => length(items), "lang" => lang})}
  end

  defp call_tool("wally_get_marketplace_blueprint", args, _ctx) do
    slug = Map.get(args, "slug")
    lang = WallyWest.Marketplace.normalize_lang(Map.get(args, "lang"))

    if is_binary(slug) and String.trim(slug) != "" do
      case WallyWest.get_marketplace_blueprint(slug, lang) do
        {:ok, bp} -> {:ok, tool_ok(bp)}
        {:error, :not_found} -> {:ok, tool_domain_error(404, :not_found)}
      end
    else
      {:rpc_error, -32_602, "Missing required argument: slug"}
    end
  end

  defp call_tool("wally_list_secret_names", args, ctx) do
    visible_pipes = WallyWest.Acl.visible_pipelines(ctx)
    bypass? = WallyWest.Acl.bypass?(ctx)
    filter_ref = blank_to_nil(Map.get(args, "pipeline_id") || Map.get(args, "pipeline"))

    case resolve_optional_visible_pipeline(filter_ref, visible_pipes) do
      {:error, :not_found} ->
        {:ok, tool_domain_error(404, :not_found)}

      {:ok, target_pipe} ->
        visible_refs =
          visible_pipes
          |> Enum.flat_map(fn p -> [p.id, p.name] end)
          |> MapSet.new()

        secrets =
          WallyWest.list_secrets()
          |> Enum.flat_map(&project_visible_secret(&1, bypass?, visible_refs, target_pipe))

        {:ok, tool_ok(%{"data" => secrets, "count" => length(secrets)})}
    end
  end

  defp call_tool("wally_diagnose_run", args, ctx) do
    run_id = blank_to_nil(Map.get(args, "run_id") || Map.get(args, "id"))
    max_bytes = clamp_log_bytes(Map.get(args, "max_log_bytes"))

    if is_nil(run_id) do
      {:rpc_error, -32_602, "Missing required argument: run_id"}
    else
      case WallyWest.get_run(run_id) do
        nil ->
          {:ok, tool_domain_error(404, :not_found)}

        run ->
          case WallyWest.Acl.readable_pipeline(ctx, WallyWest.Acl.pipeline_id_of(run)) do
            {:error, :not_found} ->
              {:ok, tool_domain_error(404, :not_found)}

            {:ok, _pipeline} ->
              {:ok, tool_ok(build_run_diagnosis(run, max_bytes))}
          end
      end
    end
  end

  defp call_tool("wally_save_pipeline", args, ctx) do
    cond do
      not mode_allows?(current_mode(), "author_only") ->
        {:ok, tool_domain_error(403, :mcp_mode_forbidden)}

      not WallyWest.Router.can_write_pipelines?(ctx) ->
        {:ok, tool_domain_error(403, :forbidden)}

      true ->
        case decode_pipeline_arg(Map.get(args, "pipeline")) do
          {:error, reason} ->
            {:ok, tool_domain_error(422, reason)}

          {:ok, body} ->
            target_id = resolve_save_target_id(args, body, ctx)
            save_pipeline_authorized(target_id, body, ctx)
        end
    end
  end

  defp call_tool("wally_system_status", _args, ctx) do
    if not WallyWest.Router.can_read?(ctx) do
      {:ok, tool_domain_error(403, :forbidden)}
    else
      ready_map =
        case WallyWest.ready() do
          {:ok, r} -> r
          {:error, r} -> r
        end

      st = resolve_state()

      {:ok,
       tool_ok(%{
         "health" => WallyWest.health(),
         "ready" => ready_map,
         "visible_pipelines_count" => length(WallyWest.Acl.visible_pipelines(ctx)),
         "mcp" => %{
           "mode" => st.mode,
           "source" => st.source,
           "locked" => st.locked,
           "tools_total" => length(tool_definitions())
         }
       })}
    end
  end

  defp call_tool("wally_list_pipelines", args, ctx) do
    if not WallyWest.Router.can_read?(ctx) do
      {:ok, tool_domain_error(403, :forbidden)}
    else
      origin_filter = blank_to_nil(string_arg(args, "origin")) || "all"
      q = blank_to_nil(string_arg(args, "q"))
      limit = clamp_int(Map.get(args, "limit"), 50, 1, 200)

      items =
        WallyWest.Acl.visible_pipelines(ctx)
        |> Enum.filter(fn p ->
          origin_ok? =
            case origin_filter do
              "all" -> true
              wanted -> to_string(Map.get(p, :origin) || "studio") == wanted
            end

          q_ok? =
            case q do
              nil ->
                true

              needle ->
                down = String.downcase(needle)

                hay =
                  [p.id, p.name, Map.get(p, :repo), Map.get(p, :provider)]
                  |> Enum.reject(&is_nil/1)
                  |> Enum.join(" ")
                  |> String.downcase()

                String.contains?(hay, down)
            end

          origin_ok? and q_ok?
        end)
        |> Enum.take(limit)
        |> Enum.map(&WallyWest.Contract.to_json/1)

      {:ok, tool_ok(%{"data" => items, "count" => length(items)})}
    end
  end

  defp call_tool("wally_list_runs", args, ctx) do
    if not WallyWest.Router.can_read?(ctx) do
      {:ok, tool_domain_error(403, :forbidden)}
    else
      visible_pipes = WallyWest.Acl.visible_pipelines(ctx)
      filter_ref = blank_to_nil(string_arg(args, "pipeline_id") || string_arg(args, "pipeline"))
      status_filter = blank_to_nil(string_arg(args, "status"))
      limit = clamp_int(Map.get(args, "limit"), 25, 1, 100)

      case resolve_optional_visible_pipeline(filter_ref, visible_pipes) do
        {:error, :not_found} ->
          {:ok, tool_domain_error(404, :not_found)}

        {:ok, target_pipe} ->
          visible_ids = MapSet.new(visible_pipes, & &1.id)

          runs =
            WallyWest.list_runs()
            |> Enum.filter(fn run ->
              acl_ok? = MapSet.member?(visible_ids, run.pipeline_id)
              pipe_ok? = is_nil(target_pipe) or run.pipeline_id == target_pipe.id
              status_ok? = is_nil(status_filter) or run.status == status_filter
              acl_ok? and pipe_ok? and status_ok?
            end)
            |> Enum.take(limit)
            |> Enum.map(&WallyWest.Contract.to_json/1)

          {:ok, tool_ok(%{"data" => runs, "count" => length(runs)})}
      end
    end
  end

  defp call_tool("wally_trigger_run", args, ctx) do
    cond do
      not mode_allows?(current_mode(), "full") ->
        {:ok, tool_domain_error(403, :mcp_mode_forbidden)}

      not WallyWest.Router.can_operate?(ctx) ->
        {:ok, tool_domain_error(403, :forbidden)}

      true ->
        ref = blank_to_nil(string_arg(args, "pipeline_id") || string_arg(args, "id"))

        if is_nil(ref) do
          {:rpc_error, -32_602, "Missing required argument: pipeline_id"}
        else
          pipeline =
            WallyWest.get_pipeline(ref) ||
              Enum.find(WallyWest.Acl.visible_pipelines(ctx), &(&1.name == ref))

          case pipeline do
            nil ->
              {:ok, tool_domain_error(404, :not_found)}

            pipe ->
              case WallyWest.Acl.authorize_operate(ctx, pipe) do
                {:error, :not_found} ->
                  {:ok, tool_domain_error(404, :not_found)}

                {:error, :forbidden} ->
                  {:ok, tool_domain_error(403, :forbidden)}

                :ok ->
                  trigger_attrs =
                    args
                    |> Map.take(["revision", "env", "parameters"])
                    |> Map.drop(["triggered_by", :triggered_by])
                    |> Map.put("kind", "manual")
                    |> Map.put("triggered_by", WallyWest.Gate.identity(ctx))

                  case WallyWest.create_trigger(pipe.id, trigger_attrs) do
                    {:ok, trigger} ->
                      sanitized = WallyWest.Router.public_trigger(trigger)
                      actor = WallyWest.Audit.actor_from_ctx(ctx)

                      WallyWest.Audit.record(
                        actor,
                        "run.trigger",
                        "run",
                        trigger.id,
                        nil,
                        WallyWest.Audit.public_hash(sanitized)
                      )

                      {:ok,
                       tool_ok(%{
                         "ok" => true,
                         "run_id" => trigger.id,
                         "trigger" => sanitized
                       })}

                    {:error, :not_found} ->
                      {:ok, tool_domain_error(404, :not_found)}

                    {:error, reason} ->
                      {:ok, tool_domain_error(422, reason)}
                  end
              end
          end
        end
    end
  end

  defp call_tool("wally_cancel_run", args, ctx) do
    cond do
      not mode_allows?(current_mode(), "full") ->
        {:ok, tool_domain_error(403, :mcp_mode_forbidden)}

      not WallyWest.Router.can_operate?(ctx) ->
        {:ok, tool_domain_error(403, :forbidden)}

      true ->
        run_id = blank_to_nil(string_arg(args, "run_id") || string_arg(args, "id"))

        if is_nil(run_id) do
          {:rpc_error, -32_602, "Missing required argument: run_id"}
        else
          case WallyWest.get_run(run_id) do
            nil ->
              {:ok, tool_domain_error(404, :not_found)}

            run ->
              pipeline = WallyWest.get_pipeline(WallyWest.Acl.pipeline_id_of(run))

              case WallyWest.Acl.authorize_operate(ctx, pipeline) do
                {:error, :not_found} ->
                  {:ok, tool_domain_error(404, :not_found)}

                {:error, :forbidden} ->
                  {:ok, tool_domain_error(403, :forbidden)}

                :ok ->
                  case WallyWest.cancel_run(run_id) do
                    {:ok, cancelled} ->
                      actor = WallyWest.Audit.actor_from_ctx(ctx)

                      WallyWest.Audit.record(
                        actor,
                        "run.cancel",
                        "run",
                        cancelled.id,
                        WallyWest.Audit.public_hash(%{"status" => run.status}),
                        WallyWest.Audit.public_hash(%{"status" => cancelled.status})
                      )

                      {:ok, tool_ok(%{"ok" => true, "run" => cancelled})}

                    {:error, :not_found} ->
                      {:ok, tool_domain_error(404, :not_found)}

                    {:error, reason} ->
                      {:ok, tool_domain_error(409, reason)}
                  end
              end
          end
        end
    end
  end

  defp call_tool("wally_decide_approval", args, ctx) do
    cond do
      not mode_allows?(current_mode(), "full") ->
        {:ok, tool_domain_error(403, :mcp_mode_forbidden)}

      not WallyWest.Router.can_operate?(ctx) ->
        {:ok, tool_domain_error(403, :forbidden)}

      true ->
        job_id = blank_to_nil(string_arg(args, "job_id") || string_arg(args, "id"))
        decision = blank_to_nil(string_arg(args, "decision"))

        cond do
          is_nil(job_id) ->
            {:rpc_error, -32_602, "Missing required argument: job_id"}

          decision not in ["approve", "reject"] ->
            {:rpc_error, -32_602,
             "Missing or invalid argument: decision (expected approve|reject)"}

          Map.has_key?(args, "note") and not is_nil(args["note"]) and not is_binary(args["note"]) ->
            {:ok, tool_domain_error(422, :unprocessable)}

          true ->
            case WallyWest.Queue.get_job(job_id) do
              nil ->
                {:ok, tool_domain_error(404, :not_found)}

              job ->
                pipeline = WallyWest.get_pipeline(WallyWest.Acl.pipeline_id_of(job))

                case WallyWest.Acl.authorize_operate(ctx, pipeline) do
                  {:error, :not_found} ->
                    {:ok, tool_domain_error(404, :not_found)}

                  {:error, :forbidden} ->
                    {:ok, tool_domain_error(403, :forbidden)}

                  :ok ->
                    ident = WallyWest.Gate.identity(ctx)
                    actor_str = ident.email || ident.principal_id || ident.method || "mcp"

                    note =
                      case Map.get(args, "note") do
                        n when is_binary(n) -> String.slice(String.trim(n), 0, 512)
                        _ -> ""
                      end

                    gate_payload = %{"actor" => actor_str, "note" => note}

                    result =
                      case decision do
                        "approve" -> WallyWest.approve_job(job_id, gate_payload, ctx)
                        "reject" -> WallyWest.reject_job(job_id, gate_payload, ctx)
                      end

                    case result do
                      {:ok, decided} ->
                        audit_action =
                          if decision == "approve", do: "job.approve", else: "job.reject"

                        WallyWest.Audit.record(
                          WallyWest.Audit.actor_from_ctx(ctx),
                          audit_action,
                          "job",
                          decided.id,
                          WallyWest.Audit.public_hash(%{"status" => "waiting_approval"}),
                          WallyWest.Audit.public_hash(%{
                            "decision" => decision,
                            "status" => decided.status
                          })
                        )

                        {:ok,
                         tool_ok(%{
                           "ok" => true,
                           "decision" => decision,
                           "job" => WallyWest.Events.enrich_job(decided)
                         })}

                      {:error, :forbidden} ->
                        {:ok, tool_domain_error(403, :forbidden)}

                      {:error, reason} ->
                        {:ok, tool_domain_error(409, reason)}
                    end
                end
            end
        end
    end
  end

  defp call_tool("wally_simulate_dag", args, ctx) do
    case parse_cost_per_minute(Map.get(args, "runner_cost_per_minute_usd")) do
      {:error, :invalid_cost_rate} ->
        {:rpc_error, -32_602, "Invalid runner_cost_per_minute_usd (expected non-negative number)"}

      {:ok, rate_usd} ->
        explicit_ws? =
          Map.has_key?(args, "workspace_id") and
            not is_nil(blank_to_nil(string_arg(args, "workspace_id")))

        requested_ws = blank_to_nil(string_arg(args, "workspace_id")) || "default"

        case resolve_simulation_pipeline(args, ctx, requested_ws, explicit_ws?) do
          {:rpc_error, _, _} = rpc_err ->
            rpc_err

          {:domain_error, status, reason} ->
            {:ok, tool_domain_error(status, reason)}

          {:ok, parsed_pipeline, resolved_pipeline_id, eff_ws} ->
            case simulate_pipeline_dag(
                   parsed_pipeline,
                   resolved_pipeline_id,
                   eff_ws,
                   rate_usd,
                   ctx
                 ) do
              {:ok, report} ->
                {:ok, tool_ok(report)}

              {:error, reason} ->
                {:ok, tool_domain_error(422, reason)}
            end
        end
    end
  end

  defp call_tool(unknown, _args, _ctx) do
    {:rpc_error, -32_602, "Unknown tool: #{unknown}"}
  end

  # --- Tool Helpers ---

  defp clamp_int(n, _default, min_v, max_v) when is_integer(n) do
    n |> max(min_v) |> min(max_v)
  end

  defp clamp_int(_, default, _min_v, _max_v), do: default

  defp parse_cost_per_minute(nil), do: {:ok, 0.008}

  defp parse_cost_per_minute(n) when is_number(n) and n >= 0 and n <= 1_000 do
    {:ok, n * 1.0}
  end

  defp parse_cost_per_minute(_), do: {:error, :invalid_cost_rate}

  defp resolve_simulation_pipeline(args, ctx, requested_ws, explicit_ws?) do
    pipe_ref = blank_to_nil(string_arg(args, "pipeline_id"))
    has_content? = Map.has_key?(args, "content") and not is_nil(Map.get(args, "content"))
    has_pipeline? = Map.has_key?(args, "pipeline") and not is_nil(Map.get(args, "pipeline"))

    cond do
      is_binary(pipe_ref) ->
        if can_read_sim_ctx?(ctx) do
          visible = WallyWest.Acl.visible_pipelines(ctx)

          found =
            Enum.find(visible, fn p ->
              p_ws =
                to_string(Map.get(p, :workspace_id) || Map.get(p, "workspace_id") || "default")

              ws_ok? = if explicit_ws?, do: p_ws == requested_ws, else: true
              ws_ok? and (p.id == pipe_ref or p.name == pipe_ref)
            end)

          case found do
            nil ->
              {:domain_error, 404, :not_found}

            pipe ->
              eff_ws =
                to_string(
                  Map.get(pipe, :workspace_id) || Map.get(pipe, "workspace_id") || requested_ws
                )

              {:ok, pipe, pipe.id, eff_ws}
          end
        else
          {:domain_error, 403, :forbidden}
        end

      has_content? or has_pipeline? ->
        raw = if has_content?, do: Map.get(args, "content"), else: Map.get(args, "pipeline")

        with {:ok, raw_map} <- decode_pipeline_arg(raw),
             {:ok, parsed} <- WallyWest.Contract.parse_pipeline(raw_map) do
          {:ok, parsed, nil, requested_ws}
        else
          {:error, reason} -> {:domain_error, 422, reason}
        end

      true ->
        {:rpc_error, -32_602, "Missing required argument: content (or pipeline) or pipeline_id"}
    end
  end

  defp can_read_sim_ctx?(ctx) when is_map(ctx) do
    if Map.has_key?(ctx, :method) or Map.has_key?(ctx, "method") do
      WallyWest.Router.can_read?(ctx)
    else
      true
    end
  end

  defp can_read_sim_ctx?(_), do: true

  defp simulate_pipeline_dag(parsed, pipeline_id, eff_ws, rate_usd, ctx) do
    declared_steps = Map.get(parsed, :steps) || []
    pipeline_runs_on = Map.get(parsed, :runs_on) || []

    with {:ok, expanded_steps} <-
           WallyWest.Templates.expand_steps(declared_steps, skip_remote_fetch: true),
         :ok <- WallyWest.Dag.validate(expanded_steps) do
      telemetry_index = build_historical_duration_index(ctx)

      step_meta_map =
        Map.new(expanded_steps, fn step ->
          eff_runs_on =
            case Map.get(step, :runs_on) do
              list when is_list(list) and list != [] -> list
              _ -> pipeline_runs_on
            end

          gate? = step_is_manual_gate?(step)
          unmatched? = if gate?, do: false, else: not safe_active_runner_matches?(eff_runs_on)

          {p50_ms, p95_ms, samples, source} =
            estimate_step_durations(step, pipeline_id, gate?, telemetry_index)

          {step.key,
           %{
             step: step,
             key: step.key,
             name: Map.get(step, :name) || step.key,
             needs: Map.get(step, :needs) || [],
             runs_on: eff_runs_on,
             unmatched_runs_on: unmatched?,
             is_approval_gate: gate?,
             matrix_group: Map.get(step, :matrix_group),
             matrix_max_parallel: Map.get(step, :matrix_max_parallel),
             matrix_total: Map.get(step, :matrix_total),
             p50_ms: p50_ms,
             p95_ms: p95_ms,
             samples: samples,
             source: source
           }}
        end)

      {:ok, topo_order} = WallyWest.Dag.kahn(expanded_steps)
      wave_numbers = compute_wave_numbers(topo_order, step_meta_map)

      max_wave =
        case Map.values(wave_numbers) do
          [] -> 0
          vals -> Enum.max(vals)
        end

      ordered_keys = Enum.map(expanded_steps, & &1.key)

      waves =
        if max_wave == 0 do
          []
        else
          for w <- 1..max_wave do
            wave_steps =
              ordered_keys
              |> Enum.filter(&(Map.get(wave_numbers, &1) == w))
              |> Enum.map(fn k ->
                m = Map.fetch!(step_meta_map, k)

                %{
                  "key" => m.key,
                  "name" => m.name,
                  "needs" => m.needs,
                  "runs_on" => m.runs_on,
                  "unmatched_runs_on" => m.unmatched_runs_on,
                  "is_approval_gate" => m.is_approval_gate,
                  "matrix_group" => m.matrix_group,
                  "estimated_p50_ms" => m.p50_ms,
                  "estimated_p95_ms" => m.p95_ms,
                  "telemetry_samples" => m.samples,
                  "telemetry_source" => m.source
                }
              end)

            %{"wave" => w, "steps" => wave_steps}
          end
        end

      matrix_groups = summarize_matrix_groups(expanded_steps)

      {crit_p50_ms, crit_p95_ms, crit_steps} =
        compute_critical_path(topo_order, step_meta_map)

      unmatched_runs_on =
        ordered_keys
        |> Enum.map(&Map.fetch!(step_meta_map, &1))
        |> Enum.filter(& &1.unmatched_runs_on)
        |> Enum.map(fn m -> %{"step_key" => m.key, "runs_on" => m.runs_on} end)

      total_compute_p50_ms =
        ordered_keys
        |> Enum.map(&Map.fetch!(step_meta_map, &1))
        |> Enum.reject(& &1.is_approval_gate)
        |> Enum.reduce(0, fn m, acc -> acc + m.p50_ms end)

      total_compute_p95_ms =
        ordered_keys
        |> Enum.map(&Map.fetch!(step_meta_map, &1))
        |> Enum.reject(& &1.is_approval_gate)
        |> Enum.reduce(0, fn m, acc -> acc + m.p95_ms end)

      est_minutes = Float.round(total_compute_p50_ms / 60_000.0, 4)
      est_cost = Float.round(total_compute_p50_ms / 60_000.0 * rate_usd, 6)
      est_minutes_p95 = Float.round(total_compute_p95_ms / 60_000.0, 4)
      est_cost_p95 = Float.round(total_compute_p95_ms / 60_000.0 * rate_usd, 6)

      {:ok,
       %{
         "ok" => true,
         "dry_run" => true,
         "workspace_id" => eff_ws,
         "pipeline_id" => pipeline_id,
         "pipeline_name" => Map.get(parsed, :name),
         "declared_steps_count" => length(declared_steps),
         "expanded_steps_count" => length(expanded_steps),
         "waves_count" => length(waves),
         "waves" => waves,
         "matrix_groups" => matrix_groups,
         "critical_path_p50_ms" => crit_p50_ms,
         "critical_path_p95_ms" => crit_p95_ms,
         "critical_path_steps" => crit_steps,
         "unmatched_runs_on" => unmatched_runs_on,
         "runner_cost_per_minute_usd" => rate_usd,
         "estimated_compute_minutes" => est_minutes,
         "estimated_cost_usd" => est_cost,
         "estimated_compute_minutes_p95" => est_minutes_p95,
         "estimated_cost_p95_usd" => est_cost_p95
       }}
    end
  end

  defp step_is_manual_gate?(step) do
    case Map.get(step, :approval) do
      nil -> false
      false -> false
      _ -> true
    end
  end

  defp safe_active_runner_matches?(runs_on) do
    if Process.whereis(WallyWest.Runners) do
      WallyWest.Runners.any_active_runner_matches?(runs_on)
    else
      runs_on == []
    end
  rescue
    _ -> runs_on == []
  end

  defp build_historical_duration_index(ctx) do
    if Process.whereis(WallyWest.Queue) || WallyWest.Storage.postgres?() do
      visible_ids =
        WallyWest.Acl.visible_pipelines(ctx)
        |> MapSet.new(& &1.id)

      jobs = WallyWest.Queue.list_jobs()

      Enum.reduce(jobs, %{by_pipe_step: %{}, by_step: %{}}, fn job, acc ->
        status = Map.get(job, :status)
        superseded? = Map.get(job, :superseded, false) == true
        pipe_id = Map.get(job, :pipeline_id)
        step_key = Map.get(job, :step_key)
        dur = completed_job_duration_ms(job)

        if status in ["succeeded", "failed"] and not superseded? and
             is_binary(pipe_id) and MapSet.member?(visible_ids, pipe_id) and
             is_binary(step_key) and is_integer(dur) and dur > 0 do
          by_ps = Map.update(acc.by_pipe_step, {pipe_id, step_key}, [dur], &[dur | &1])
          by_s = Map.update(acc.by_step, step_key, [dur], &[dur | &1])
          %{by_pipe_step: by_ps, by_step: by_s}
        else
          acc
        end
      end)
    else
      %{by_pipe_step: %{}, by_step: %{}}
    end
  rescue
    _ -> %{by_pipe_step: %{}, by_step: %{}}
  end

  defp completed_job_duration_ms(job) do
    case {Map.get(job, :started_at), Map.get(job, :finished_at)} do
      {%DateTime{} = st, %DateTime{} = fin} ->
        diff = DateTime.diff(fin, st, :millisecond)
        if diff > 0, do: diff, else: nil

      _ ->
        case Map.get(job, :duration_ms) do
          d when is_integer(d) and d > 0 -> d
          _ -> nil
        end
    end
  end

  defp estimate_step_durations(_step, _pipeline_id, true, _index) do
    {0, 0, 0, "manual_gate"}
  end

  defp estimate_step_durations(step, pipeline_id, false, index) do
    key = step.key
    group = Map.get(step, :matrix_group)

    samples =
      cond do
        is_binary(pipeline_id) and Map.has_key?(index.by_pipe_step, {pipeline_id, key}) ->
          Map.fetch!(index.by_pipe_step, {pipeline_id, key})

        is_binary(pipeline_id) and is_binary(group) and
            Map.has_key?(index.by_pipe_step, {pipeline_id, group}) ->
          Map.fetch!(index.by_pipe_step, {pipeline_id, group})

        Map.has_key?(index.by_step, key) ->
          Map.fetch!(index.by_step, key)

        is_binary(group) and Map.has_key?(index.by_step, group) ->
          Map.fetch!(index.by_step, group)

        true ->
          []
      end

    if samples != [] do
      sorted = Enum.sort(samples)
      p50 = percentile_ms(sorted, 0.50)
      p95 = percentile_ms(sorted, 0.95)
      {p50, max(p95, p50), length(sorted), "historical"}
    else
      {p50, p95} = heuristic_step_duration_ms(step)
      {p50, p95, 0, "heuristic"}
    end
  end

  defp percentile_ms([single], _q), do: single

  defp percentile_ms(sorted, q) when is_list(sorted) and sorted != [] do
    n = length(sorted)
    rank = Float.ceil(q * n) |> trunc() |> max(1) |> min(n)
    Enum.at(sorted, rank - 1)
  end

  defp heuristic_step_duration_ms(step) do
    cmds_count =
      case Map.get(step, :commands) do
        list when is_list(list) -> length(list)
        _ -> 1
      end

    base = 10_000 + max(cmds_count, 1) * 5_000

    oci_extra =
      case Map.get(step, :image) do
        img when is_binary(img) and img != "" -> 10_000
        _ -> 0
      end

    scm_extra = if is_map(Map.get(step, :source)), do: 8_000, else: 0
    p50 = base + oci_extra + scm_extra
    {p50, round(p50 * 1.5)}
  end

  defp compute_wave_numbers(topo_order, step_meta_map) do
    Enum.reduce(topo_order, %{}, fn key, acc ->
      needs = Map.fetch!(step_meta_map, key).needs

      wave =
        case needs do
          [] ->
            1

          deps ->
            1 + (deps |> Enum.map(&Map.get(acc, &1, 1)) |> Enum.max())
        end

      Map.put(acc, key, wave)
    end)
  end

  defp summarize_matrix_groups(expanded_steps) do
    {ordered_groups, grouped_map} =
      Enum.reduce(expanded_steps, {[], %{}}, fn step, {order_acc, map_acc} ->
        case Map.get(step, :matrix_group) do
          grp when is_binary(grp) and grp != "" ->
            next_order = if grp in order_acc, do: order_acc, else: order_acc ++ [grp]
            next_map = Map.update(map_acc, grp, [step], &(&1 ++ [step]))
            {next_order, next_map}

          _ ->
            {order_acc, map_acc}
        end
      end)

    Enum.map(ordered_groups, fn grp ->
      cells = Map.fetch!(grouped_map, grp)
      first = hd(cells)

      %{
        "group" => grp,
        "cells_count" => length(cells),
        "fail_fast" => Map.get(first, :matrix_fail_fast, true) != false,
        "max_parallel" => Map.get(first, :matrix_max_parallel),
        "cell_keys" => Enum.map(cells, & &1.key)
      }
    end)
  end

  defp compute_critical_path([], _step_meta_map), do: {0, 0, []}

  defp compute_critical_path(topo_order, step_meta_map) do
    dp =
      Enum.reduce(topo_order, %{}, fn key, acc ->
        m = Map.fetch!(step_meta_map, key)

        batch_factor =
          case {m.matrix_total, m.matrix_max_parallel} do
            {tot, mp} when is_integer(tot) and is_integer(mp) and mp >= 1 and tot > mp ->
              div(tot + mp - 1, mp)

            _ ->
              1
          end

        eff_p50 = m.p50_ms * batch_factor
        eff_p95 = m.p95_ms * batch_factor

        {best_prev_p50, best_path} =
          case m.needs do
            [] ->
              {0, []}

            deps ->
              deps
              |> Enum.map(fn dep ->
                prev = Map.fetch!(acc, dep)
                {prev.p50, prev.path}
              end)
              |> Enum.max_by(&elem(&1, 0))
          end

        best_prev_p95 =
          case m.needs do
            [] -> 0
            deps -> deps |> Enum.map(&Map.fetch!(acc, &1).p95) |> Enum.max()
          end

        Map.put(acc, key, %{
          p50: best_prev_p50 + eff_p50,
          p95: best_prev_p95 + eff_p95,
          path: best_path ++ [key]
        })
      end)

    {_sink_key, best_p50_entry} = Enum.max_by(dp, fn {_k, v} -> v.p50 end)
    max_p95 = dp |> Map.values() |> Enum.map(& &1.p95) |> Enum.max()

    {best_p50_entry.p50, max_p95, best_p50_entry.path}
  end

  defp resolve_optional_visible_pipeline(nil, _visible_pipes), do: {:ok, nil}

  defp resolve_optional_visible_pipeline(ref, visible_pipes) when is_binary(ref) do
    case Enum.find(visible_pipes, &(&1.id == ref or &1.name == ref)) do
      nil -> {:error, :not_found}
      pipe -> {:ok, pipe}
    end
  end

  defp project_visible_secret(item, bypass?, visible_refs, target_pipe) when is_map(item) do
    pipes =
      case Map.get(item, "pipelines") do
        list when is_list(list) -> list
        _ -> []
      end

    branches =
      case Map.get(item, "branches") do
        list when is_list(list) -> list
        _ -> []
      end

    {allowed?, sanitized_pipes} =
      cond do
        pipes == [] ->
          {true, []}

        bypass? ->
          {true, pipes}

        true ->
          filtered = Enum.filter(pipes, &MapSet.member?(visible_refs, &1))
          {filtered != [], filtered}
      end

    matches_target? =
      case target_pipe do
        nil -> true
        p -> pipes == [] or p.id in sanitized_pipes or p.name in sanitized_pipes
      end

    if allowed? and matches_target? do
      projected =
        %{
          "name" => Map.get(item, "name"),
          "type" => Map.get(item, "type") || "env",
          "pipelines" => sanitized_pipes,
          "branches" => branches
        }
        |> Map.take(["name", "type", "pipelines", "branches"])

      [projected]
    else
      []
    end
  end

  defp clamp_log_bytes(n) when is_integer(n) and n >= 512 and n <= @max_diag_log_bytes, do: n
  defp clamp_log_bytes(n) when is_integer(n) and n > @max_diag_log_bytes, do: @max_diag_log_bytes
  defp clamp_log_bytes(n) when is_integer(n) and n < 512, do: 512
  defp clamp_log_bytes(_), do: @default_diag_log_bytes

  defp build_run_diagnosis(run, max_bytes) do
    steps = Map.get(run, :steps) || []

    step_summaries =
      Enum.map(steps, fn s ->
        %{
          "key" => s.key,
          "name" => s.name,
          "kind" => s.kind,
          "status" => s.status,
          "exit_code" => s.exit_code,
          "error" => s.error,
          "attempt" => s.attempt,
          "job_id" => s.job_id,
          "runner_name" => s.runner_name,
          "runs_on" => s.runs_on,
          "unmatched_runs_on" => s.unmatched_runs_on
        }
      end)

    attention_steps =
      steps
      |> Enum.filter(fn s ->
        s.status in ["failed", "cancelled", "waiting_approval"] or
          not is_nil(s.error) or
          s.unmatched_runs_on == true
      end)
      |> Enum.map(&diagnose_step(&1, max_bytes))

    WallyWest.Contract.to_json(%{
      "run_id" => run.id,
      "pipeline_id" => run.pipeline_id,
      "pipeline_name" => run.pipeline_name,
      "status" => run.status,
      "kind" => run.kind,
      "provider" => run.provider,
      "repo" => run.repo,
      "revision" => run.revision,
      "inserted_at" => run.inserted_at,
      "tests" => run.tests,
      "failed_cases" => run.failed_cases,
      "steps" => step_summaries,
      "failed_steps" => attention_steps,
      "summary_hints" => run_level_hints(run, attention_steps)
    })
  end

  defp diagnose_step(step, max_bytes) do
    {log_tail, log_total_bytes, log_truncated?} =
      case step.job_id && WallyWest.Queue.get_job(step.job_id) do
        job when is_map(job) ->
          raw = WallyWest.LogStore.resolve_log(job)
          total = byte_size(raw)

          if total <= max_bytes do
            {WallyWest.Queue.sanitize_utf8(raw), total, false}
          else
            slice = binary_part(raw, total - max_bytes, max_bytes)
            {WallyWest.Queue.sanitize_utf8(slice), total, true}
          end

        _ ->
          {"", 0, false}
      end

    %{
      "key" => step.key,
      "name" => step.name,
      "job_id" => step.job_id,
      "status" => step.status,
      "exit_code" => step.exit_code,
      "error" => step.error,
      "attempt" => step.attempt,
      "unmatched_runs_on" => step.unmatched_runs_on,
      "log_total_bytes" => log_total_bytes,
      "log_truncated" => log_truncated?,
      "log_tail" => log_tail,
      "hints" => step_hints(step)
    }
  end

  defp step_hints(step) do
    hints = []

    hints =
      if step.unmatched_runs_on == true do
        hints ++
          [
            "Nenhum runner online possui todas as tags exigidas em runs_on (#{Enum.join(step.runs_on || [], ", ")})."
          ]
      else
        hints
      end

    hints =
      case step.error do
        "STEP_ISOLATION_UNAVAILABLE" ->
          hints ++
            [
              "Isolamento de usuário de step indisponível: verifique wally-step-helper/su-exec e o usuário WALLY_STEP_USER."
            ]

        "IMAGE_RUNTIME_UNAVAILABLE" ->
          hints ++
            [
              "Runtime OCI (podman ou docker acessível) indisponível no runner que executou este step."
            ]

        "EGRESS_ALLOWLIST_EMPTY" ->
          hints ++
            [
              "O step declara network='egress', mas WALLY_EGRESS_ALLOWLIST está vazia no controlador/runner."
            ]

        "CONNECTOR_NOT_CONFIGURED" ->
          hints ++ ["Conector SCM não configurado para realizar checkout do bloco source."]

        "CLONE_FAILED" ->
          hints ++
            [
              "Falha no git clone/fetch do repositório; verifique revisão, URL e escopo do token SCM."
            ]

        err when is_binary(err) and err != "" ->
          hints ++ ["Código de erro reportado pelo motor: #{err}."]

        _ ->
          hints
      end

    cond do
      step.status == "waiting_approval" ->
        hints ++ ["Step retido aguardando aprovação manual no gate RBAC/SoD."]

      is_integer(step.exit_code) and step.exit_code != 0 ->
        hints ++
          [
            "Processo encerrou com exit_code=#{step.exit_code}; inspecione log_tail para o comando que abortou sob set -e."
          ]

      true ->
        hints
    end
  end

  defp run_level_hints(run, attention_steps) do
    cond do
      run.status == "succeeded" ->
        ["Run concluída com sucesso em todos os nós obrigatórios da DAG."]

      run.status == "waiting_approval" ->
        ["Run aguardando aprovação manual em um ou mais gates."]

      attention_steps != [] ->
        Enum.flat_map(attention_steps, &(&1["hints"] || [])) |> Enum.uniq()

      true ->
        ["Run em estado '#{run.status}'."]
    end
  end

  defp decode_pipeline_arg(raw) when is_binary(raw) do
    case WallyWest.Jsonc.decode(raw) do
      {:ok, decoded} when is_map(decoded) and not is_struct(decoded) ->
        {:ok, unwrap_pipeline(decoded)}

      _ ->
        {:error, :invalid_jsonc}
    end
  end

  defp decode_pipeline_arg(map) when is_map(map) and not is_struct(map) do
    {:ok, unwrap_pipeline(map)}
  end

  defp decode_pipeline_arg(_), do: {:error, :invalid_pipeline}

  defp unwrap_pipeline(decoded) when is_map(decoded) do
    if is_map(decoded["pipeline"]) and is_list(get_in(decoded, ["pipeline", "steps"])) do
      decoded["pipeline"]
    else
      decoded
    end
  end

  defp resolve_save_target_id(args, body, ctx) do
    explicit_id = blank_to_nil(Map.get(args, "id") || Map.get(args, "pipeline_id"))

    cond do
      is_binary(explicit_id) ->
        explicit_id

      Map.get(args, "upsert") == true and is_binary(body["name"]) ->
        wanted = String.trim(body["name"])

        case Enum.find(WallyWest.Acl.visible_pipelines(ctx), &(&1.name == wanted)) do
          %{id: id} -> id
          _ -> nil
        end

      true ->
        nil
    end
  end

  defp save_pipeline_authorized(nil, body, ctx) do
    cond do
      WallyWest.Router.acl_create_forbidden?(ctx, body) ->
        {:ok, tool_domain_error(403, :forbidden)}

      true ->
        case WallyWest.Router.authorize_upstream_input(ctx, body) do
          {:error, status, reason} ->
            {:ok, tool_domain_error(status, reason)}

          :ok ->
            actor = WallyWest.Audit.actor_from_ctx(ctx)

            case WallyWest.create_pipeline(body, actor) do
              {:ok, created} ->
                {:ok,
                 tool_ok(%{
                   "ok" => true,
                   "action" => "created",
                   "pipeline" => WallyWest.Contract.to_json(created)
                 })}

              {:error, reason} ->
                {:ok, tool_domain_error(422, reason)}
            end
        end
    end
  end

  defp save_pipeline_authorized(id, body, ctx) when is_binary(id) do
    case WallyWest.get_pipeline(id) do
      nil ->
        {:ok, tool_domain_error(404, :not_found)}

      current ->
        case WallyWest.Acl.authorize_operate(ctx, current) do
          {:error, :not_found} ->
            {:ok, tool_domain_error(404, :not_found)}

          {:error, :forbidden} ->
            {:ok, tool_domain_error(403, :forbidden)}

          :ok ->
            if WallyWest.Router.acl_update_forbidden?(ctx, body, current) do
              {:ok, tool_domain_error(403, :forbidden)}
            else
              case WallyWest.Router.authorize_upstream_input(ctx, body) do
                {:error, status, reason} ->
                  {:ok, tool_domain_error(status, reason)}

                :ok ->
                  actor = WallyWest.Audit.actor_from_ctx(ctx)

                  case WallyWest.update_pipeline(id, body, actor) do
                    {:ok, updated} ->
                      {:ok,
                       tool_ok(%{
                         "ok" => true,
                         "action" => "updated",
                         "pipeline" => WallyWest.Contract.to_json(updated)
                       })}

                    {:error, :not_found} ->
                      {:ok, tool_domain_error(404, :not_found)}

                    {:error, :gitops_readonly} ->
                      {:ok, tool_domain_error(409, :gitops_readonly)}

                    {:error, reason} ->
                      {:ok, tool_domain_error(422, reason)}
                  end
              end
            end
        end
    end
  end

  defp tool_ok(payload) when is_map(payload) do
    clean = WallyWest.Contract.to_json(payload)

    %{
      "isError" => false,
      "content" => [
        %{
          "type" => "text",
          "text" => Jason.encode!(clean)
        }
      ],
      "structuredContent" => clean
    }
  end

  defp tool_domain_error(http_status, reason) do
    payload = %{
      "ok" => false,
      "status" => http_status,
      "error" => WallyWest.Contract.error_code(reason),
      "detail" => WallyWest.Contract.error_detail(reason)
    }

    %{
      "isError" => true,
      "content" => [
        %{
          "type" => "text",
          "text" => Jason.encode!(payload)
        }
      ],
      "structuredContent" => payload
    }
  end

  # --- MCP Resources ---

  def resources_catalog do
    base = [
      %{
        "uri" => "wally://schema/pipeline",
        "name" => "Wally West Pipeline JSON Schema",
        "description" => "JSON Schema Draft 2020-12 completo para validação de .wally.json.",
        "mimeType" => "application/json"
      },
      %{
        "uri" => "wally://catalog/plugins",
        "name" => "Wally West Step Plugins Catalog",
        "description" => "Catálogo de Step Plugins tipados (built-in curados e customizados).",
        "mimeType" => "application/json"
      },
      %{
        "uri" => "wally://catalog/marketplace",
        "name" => "Wally West Official Marketplace Blueprints",
        "description" => "Catálogo oficial de blueprints prontos de CI/CD e DevSecOps.",
        "mimeType" => "application/json"
      }
    ]

    blueprint_resources =
      WallyWest.Marketplace.list(lang: "pt-BR")
      |> Enum.map(fn bp ->
        %{
          "uri" => "wally://marketplace/" <> bp["slug"],
          "name" => bp["title"],
          "description" => bp["summary"],
          "mimeType" => "application/json"
        }
      end)

    base ++ blueprint_resources
  end

  def resource_templates_catalog do
    [
      %{
        "uriTemplate" => "wally://marketplace/{slug}",
        "name" => "Wally West Marketplace Blueprint",
        "description" => "Acessa um blueprint oficial do Marketplace pelo slug.",
        "mimeType" => "application/json"
      }
    ]
  end

  defp read_resource("wally://schema/pipeline" = uri) do
    {:ok, json_resource_contents(uri, WallyWest.Schema.pipeline_schema())}
  end

  defp read_resource("wally://catalog/plugins" = uri) do
    items = WallyWest.list_plugins()
    {:ok, json_resource_contents(uri, %{"data" => items, "count" => length(items)})}
  end

  defp read_resource("wally://catalog/marketplace" = uri) do
    items = WallyWest.list_marketplace()
    {:ok, json_resource_contents(uri, %{"data" => items, "count" => length(items)})}
  end

  defp read_resource("wally://marketplace/" <> rest = uri) do
    parsed = URI.parse("wally://marketplace/" <> rest)
    slug = String.trim_leading(parsed.path || "", "/")
    query = if is_binary(parsed.query), do: URI.decode_query(parsed.query), else: %{}
    lang = WallyWest.Marketplace.normalize_lang(query["lang"])

    if slug == "" or String.contains?(slug, "/") do
      {:rpc_error, -32_002, "Resource not found: #{uri}"}
    else
      case WallyWest.get_marketplace_blueprint(slug, lang) do
        {:ok, bp} -> {:ok, json_resource_contents(uri, bp)}
        {:error, :not_found} -> {:rpc_error, -32_002, "Resource not found: #{uri}"}
      end
    end
  end

  defp read_resource(uri) do
    {:rpc_error, -32_002, "Resource not found: #{uri}"}
  end

  defp json_resource_contents(uri, payload) do
    %{
      "contents" => [
        %{
          "uri" => uri,
          "mimeType" => "application/json",
          "text" => Jason.encode!(WallyWest.Contract.to_json(payload))
        }
      ]
    }
  end

  # --- MCP Prompts ---

  def prompts_catalog do
    [
      %{
        "name" => "author_ci_pipeline",
        "description" =>
          "Cria uma pipeline .wally.json idiomática para a stack alvo usando Step Plugins tipados e validando no linter.",
        "arguments" => [
          %{
            "name" => "stack",
            "description" => "Linguagem/runtime principal (ex.: elixir, rust, go, nodejs).",
            "required" => true
          },
          %{
            "name" => "deploy_target",
            "description" => "Alvo de deploy opcional (ex.: eks, aks, oci, none).",
            "required" => false
          }
        ]
      },
      %{
        "name" => "harden_pipeline_secops",
        "description" =>
          "Endurece uma pipeline existente aplicando plugins SecOps (SBOM, CVE scan, build OCI) e gate manual com Segregação de Funções (SoD).",
        "arguments" => [
          %{
            "name" => "pipeline_id",
            "description" => "ID ou nome opcional da pipeline alvo.",
            "required" => false
          }
        ]
      },
      %{
        "name" => "troubleshoot_failed_run",
        "description" =>
          "Investiga uma run falha com wally_diagnose_run e propõe correção validada sem expor segredos.",
        "arguments" => [
          %{
            "name" => "run_id",
            "description" => "ID da run a diagnosticar.",
            "required" => true
          }
        ]
      }
    ]
  end

  defp get_prompt("author_ci_pipeline", args) do
    stack = blank_to_nil(string_arg(args, "stack")) || "application"
    target = blank_to_nil(string_arg(args, "deploy_target")) || "none"

    text = """
    Projete uma pipeline `.wally.json` para a stack `#{stack}` (alvo de deploy: `#{target}`):
    1. Consulte `wally_get_schema`, `wally_list_plugins` e `wally_list_marketplace` para reaproveitar blueprints oficiais e plugins curados (`secops-cve-scan@1`, `sbom-cyclonedx@1`, `oci-hardened-build@1`, `eks-rollout@1`, `aks-rollout@1`, `node-ci-guard@1`).
    2. Confira nomes de segredos existentes com `wally_list_secret_names` sem solicitar valores em texto claro.
    3. Valide obrigatoriamente o JSON/JSONC em `wally_lint_pipeline` até obter `"valid": true` antes de salvar via `wally_save_pipeline`.
    """

    {:ok, prompt_response("Autoria guiada de pipeline .wally.json (#{stack})", String.trim(text))}
  end

  defp get_prompt("harden_pipeline_secops", args) do
    target = blank_to_nil(string_arg(args, "pipeline_id")) || "pipeline atual"

    text = """
    Audite e endureça a segurança DevSecOps da `#{target}` no Wally West:
    1. Substitua scanners shell ad-hoc pelos plugins tipados `sbom-cyclonedx@1`, `secops-cve-scan@1` e `oci-hardened-build@1` (consumindo `$WALLY_INPUT_*`, zero `${{`).
    2. Mantenha steps OCI isolados (`network: "none"` por padrão, usando `"egress"` somente quando indispensável para download de pacotes).
    3. Adicione um step de gate manual antes do deploy com `"approval": {"roles": ["wally:admin", "secops:approver"], "forbid_trigger_author": true}` (Segregação de Funções).
    4. Valide o resultado com `wally_lint_pipeline`.
    """

    {:ok, prompt_response("Hardening DevSecOps e Supply-Chain (#{target})", String.trim(text))}
  end

  defp get_prompt("troubleshoot_failed_run", args) do
    run_id = blank_to_nil(string_arg(args, "run_id")) || "<run_id>"

    text = """
    Execute o diagnóstico de causa-raiz (RCA) para a run `#{run_id}`:
    1. Verifique a saúde geral do motor com `wally_system_status` e inspecione `wally_diagnose_run` com `{"run_id": "#{run_id}"}` para correlacionar `failed_steps`, `exit_code`, `error`, `log_tail` redatado, `failed_cases` JUnit e `hints`.
    2. Caso suspeite de variável ou credencial ausente, verifique apenas os metadados de escopo em `wally_list_secret_names` (nunca exponha segredos).
    3. Apresente a causa-raiz exata e valide qualquer ajuste de `.wally.json` via `wally_lint_pipeline`.
    """

    {:ok, prompt_response("Diagnóstico SRE de run falha (#{run_id})", String.trim(text))}
  end

  defp get_prompt(unknown, _args) do
    {:rpc_error, -32_602, "Unknown prompt: #{unknown}"}
  end

  defp prompt_response(description, text) do
    %{
      "description" => description,
      "messages" => [
        %{
          "role" => "user",
          "content" => %{
            "type" => "text",
            "text" => text
          }
        }
      ]
    }
  end

  defp string_arg(args, key) when is_map(args) do
    case Map.get(args, key) do
      v when is_binary(v) -> v
      _ -> nil
    end
  end

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(v) when is_binary(v) do
    t = String.trim(v)
    if t == "", do: nil, else: t
  end

  defp blank_to_nil(_), do: nil

  # --- JSON-RPC Error Builders ---

  defp invalid_request(id, message \\ "Invalid Request") do
    rpc_error(id, -32_600, message)
  end

  defp rpc_error(id, code, message) do
    %{
      "jsonrpc" => "2.0",
      "id" => id,
      "error" => %{
        "code" => code,
        "message" => message
      }
    }
  end
end
