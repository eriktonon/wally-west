defmodule WallyWest.PluginPlug do
  @moduledoc """
  Enforcement server-side da allowlist de rotas (`@fetch_allowlist`) para chamadas com
  `X-Wally-Plugin-Id` (host SPA) e `method: "plugin_key"` (modo service e OBO),
  além de validação do corpo de trigger (ADR-119 §5.6, §7.3, §7.4, E-04, T-08, T-24).
  """

  import Plug.Conn

  @id_seg_regex ~r/\A[A-Za-z0-9._-]{1,128}\z/

  @doc """
  Verifica se a requisição atual é permitida para o contexto autenticado `ctx`.
  Retorna `:ok` ou `{:error, status, code, message}`.
  Nunca amplia permissões; apenas estreita.
  """
  def enforce(conn, %{method: "plugin_key"} = ctx) do
    plugin_id = get_in(ctx, [:principal, "plugin_id"])
    header_plugin_id = conn |> get_req_header("x-wally-plugin-id") |> List.first()

    cond do
      is_binary(header_plugin_id) and header_plugin_id != "" and header_plugin_id != plugin_id ->
        audit_scope_denied(plugin_id)
        {:error, 403, "plugin_scope_denied", "X-Wally-Plugin-Id diverge da API key"}

      true ->
        perms = effective_plugin_perms(ctx)
        has_obo? = is_map(Map.get(ctx, :obo_snapshot))
        route_perm = required_permission_for_route(conn.method, conn.path_info)

        cond do
          is_nil(route_perm) ->
            audit_scope_denied(plugin_id)
            {:error, 403, "plugin_scope_denied", "rota não permitida na allowlist de plugins"}

          route_perm in ["runs:trigger", "runs:logs:read", "runs:artifacts:read"] and not has_obo? ->
            audit_scope_denied(plugin_id)
            {:error, 403, "obo_required", "#{route_perm} exige X-Wally-On-Behalf-Of válido"}

          route_perm not in perms ->
            audit_scope_denied(plugin_id)
            {:error, 403, "plugin_scope_denied", "plugin não possui permissão #{route_perm}"}

          true ->
            :ok
        end
    end
  end

  def enforce(conn, _ctx) do
    case conn |> get_req_header("x-wally-plugin-id") |> List.first() do
      nil ->
        :ok

      "" ->
        :ok

      plugin_id ->
        case WallyWest.PluginHost.get_record(plugin_id) do
          {:ok, %{"state" => "enabled", "granted" => granted}} ->
            case required_permission_for_route(conn.method, conn.path_info) do
              nil ->
                audit_scope_denied(plugin_id)
                {:error, 403, "plugin_scope_denied", "rota fora da allowlist de plugins"}

              perm ->
                if perm in (granted || []) do
                  :ok
                else
                  audit_scope_denied(plugin_id)

                  {:error, 403, "plugin_scope_denied",
                   "plugin #{plugin_id} não possui permissão #{perm}"}
                end
            end

          _ ->
            audit_scope_denied(plugin_id)
            {:error, 403, "plugin_scope_denied", "plugin inexistente ou desabilitado"}
        end
    end
  end

  @doc """
  Mapeia `(method, path_info)` normalizado do `Plug.Router` para a permissão do
  enum fechado da §2.3 / §5.6 (rotas reais do `router.ex`).
  Retorna `nil` para qualquer rota fora da allowlist.
  """
  def required_permission_for_route("GET", ["api", "v1", "pipelines"]), do: "pipelines:read"

  def required_permission_for_route("GET", ["api", "v1", "pipelines", id]) do
    if valid_id_seg?(id), do: "pipelines:read", else: nil
  end

  def required_permission_for_route("GET", ["api", "v1", "runs"]), do: "runs:read"

  def required_permission_for_route("GET", ["api", "v1", "runs", id]) do
    if valid_id_seg?(id), do: "runs:read", else: nil
  end

  def required_permission_for_route("GET", ["api", "v1", "jobs"]), do: "runs:read"

  def required_permission_for_route("GET", ["api", "v1", "jobs", id]) do
    if valid_id_seg?(id), do: "runs:read", else: nil
  end

  def required_permission_for_route("GET", ["api", "v1", "jobs", id, "log"]) do
    if valid_id_seg?(id), do: "runs:logs:read", else: nil
  end

  def required_permission_for_route("GET", ["api", "v1", "jobs", id, "artifacts"]) do
    if valid_id_seg?(id), do: "runs:artifacts:read", else: nil
  end

  def required_permission_for_route("GET", ["api", "v1", "jobs", id, "artifacts", filename]) do
    if valid_id_seg?(id) and valid_artifact_filename?(filename),
      do: "runs:artifacts:read",
      else: nil
  end

  def required_permission_for_route("GET", ["api", "v1", "runners"]), do: "runners:read"

  def required_permission_for_route("POST", ["api", "v1", "pipelines", id, "triggers"]) do
    if valid_id_seg?(id), do: "runs:trigger", else: nil
  end

  def required_permission_for_route("GET", ["api", "v1", "events"]), do: "events:read"

  def required_permission_for_route("GET", ["api", "v1", "plugins", pid, "storage"]) do
    if WallyWest.PluginStorage.valid_plugin_id?(pid), do: "plugin:storage", else: nil
  end

  def required_permission_for_route("GET", ["api", "v1", "plugins", pid, "storage-usage"]) do
    if WallyWest.PluginStorage.valid_plugin_id?(pid), do: "plugin:storage", else: nil
  end

  def required_permission_for_route(method, ["api", "v1", "plugins", pid, "storage", key])
      when method in ["GET", "PUT", "DELETE"] do
    if WallyWest.PluginStorage.valid_plugin_id?(pid) and WallyWest.PluginStorage.valid_key?(key),
      do: "plugin:storage",
      else: nil
  end

  def required_permission_for_route(_, _), do: nil

  @doc """
  Valida o corpo de `POST /api/v1/pipelines/:id/triggers` quando chamado via plugin
  (`plugin_key` ou `X-Wally-Plugin-Id`, E-04 / TM-23 / T-08).
  Rejeita `env`, `steps`, `secrets`, `triggered_by`, `via_plugin` com `{:error, :plugin_scope_denied}`.
  """
  def validate_trigger_body(body, pipeline) when is_map(body) and is_map(pipeline) do
    forbidden = ~w(env steps secrets triggered_by via_plugin)

    has_forbidden? =
      Enum.any?(forbidden, fn k ->
        Map.has_key?(body, k) or Map.has_key?(body, String.to_atom(k))
      end)

    cond do
      has_forbidden? ->
        {:error, :plugin_scope_denied,
         "campos env/steps/secrets/triggered_by/via_plugin não permitidos via plugin"}

      true ->
        allowed_top = ~w(pipeline_id ref revision branch params parameters kind)
        unknown = Enum.reject(Map.keys(body), &(to_string(&1) in allowed_top))

        cond do
          unknown != [] ->
            {:error, :plugin_scope_denied, "campos não permitidos no trigger via plugin"}

          Map.get(body, "kind") not in [nil, "manual"] ->
            {:error, :plugin_scope_denied, "kind deve ser manual"}

          true ->
            validate_declared_params(body, pipeline)
        end
    end
  end

  def validate_trigger_body(_, _), do: {:error, :plugin_scope_denied, "corpo de trigger inválido"}

  def plugin_triggered_request?(conn, ctx) do
    ctx.method == "plugin_key" or
      (conn |> get_req_header("x-wally-plugin-id") |> List.first() || "") != ""
  end

  def plugin_id_from_request(_conn, %{method: "plugin_key"} = ctx) do
    get_in(ctx, [:principal, "plugin_id"])
  end

  def plugin_id_from_request(conn, _ctx) do
    case conn |> get_req_header("x-wally-plugin-id") |> List.first() do
      id when is_binary(id) and id != "" -> id
      _ -> nil
    end
  end

  defp validate_declared_params(body, pipeline) do
    raw_params = Map.get(body, "parameters") || Map.get(body, "params")

    case raw_params do
      nil ->
        {:ok, normalize_trigger_body(body)}

      params when is_map(params) ->
        declared =
          (Map.get(pipeline, :parameters) || Map.get(pipeline, "parameters") || [])
          |> Enum.map(fn p -> Map.get(p, :name) || Map.get(p, "name") end)
          |> Enum.reject(&is_nil/1)
          |> MapSet.new()

        if Enum.all?(Map.keys(params), &MapSet.member?(declared, to_string(&1))) do
          {:ok, normalize_trigger_body(body)}
        else
          {:error, :plugin_scope_denied, "parâmetros não declarados na pipeline"}
        end

      _ ->
        {:error, :plugin_scope_denied, "parameters deve ser um objeto"}
    end
  end

  defp normalize_trigger_body(body) do
    body =
      case {Map.get(body, "ref"), Map.get(body, "revision")} do
        {ref, nil} when is_binary(ref) -> Map.put(body, "revision", ref)
        _ -> body
      end

    case {Map.get(body, "params"), Map.get(body, "parameters")} do
      {p, nil} when is_map(p) -> body |> Map.put("parameters", p) |> Map.delete("params")
      _ -> Map.delete(body, "params")
    end
    |> Map.drop(["ref", "pipeline_id"])
  end

  defp effective_plugin_perms(%{obo_perms: perms}) when is_list(perms), do: perms
  defp effective_plugin_perms(%{principal: %{"perms" => perms}}) when is_list(perms), do: perms
  defp effective_plugin_perms(_), do: []

  defp valid_id_seg?(seg) when is_binary(seg) do
    seg not in [".", ".."] and Regex.match?(@id_seg_regex, seg)
  end

  defp valid_id_seg?(_), do: false

  defp valid_artifact_filename?(name) when is_binary(name) do
    size = byte_size(name)

    size >= 1 and size <= 255 and
      name not in [".", ".."] and
      not String.contains?(name, ["/", "\\", <<0>>, "\r", "\n"])
  end

  defp valid_artifact_filename?(_), do: false

  defp audit_scope_denied(plugin_id) when is_binary(plugin_id) do
    if WallyWest.PluginHost.allow_rate?({:audit_scope_denied, plugin_id}, 1, 60) do
      WallyWest.Audit.record("system", "plugin.scope.denied", "plugin", plugin_id, nil, nil)
    end
  end

  defp audit_scope_denied(_), do: :ok
end
