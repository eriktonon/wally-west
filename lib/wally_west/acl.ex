defmodule WallyWest.Acl do
  @moduledoc """
  ACL aditiva por pipeline. Sem `acl`, valem só os papéis globais.
  `wally:admin` e `iam:admin` veem e operam tudo. Token admin local e
  rede de laboratório continuam ignorando RBAC, como hoje.
  """

  def bypass?(ctx) when is_map(ctx) do
    method = Map.get(ctx, :method) || Map.get(ctx, "method")
    roles = roles(ctx)

    cond do
      method in ["admin_token", "local_network"] -> true
      admin_role?(roles) -> true
      true -> false
    end
  end

  def bypass?(_), do: false

  def can_read?(%{method: "plugin_key", obo_snapshot: snapshot} = ctx, pipeline)
      when is_map(snapshot) and is_map(pipeline) do
    pipeline_in_plugin_scope?(ctx, pipeline) and can_read?(snapshot, pipeline)
  end

  def can_read?(%{method: "plugin_key"} = ctx, pipeline) when is_map(pipeline) do
    pipeline_in_plugin_scope?(ctx, pipeline)
  end

  def can_read?(ctx, pipeline) when is_map(pipeline) do
    cond do
      bypass?(ctx) ->
        true

      role_allowed?(roles(ctx), read_roles(pipeline), true) ->
        true

      is_list(operate_roles(pipeline)) and
          role_allowed?(roles(ctx), operate_roles(pipeline), false) ->
        true

      true ->
        false
    end
  end

  def can_read?(_, _), do: false

  def can_operate?(%{method: "plugin_key", obo_snapshot: snapshot} = ctx, pipeline)
      when is_map(snapshot) and is_map(pipeline) do
    perms = Map.get(ctx, :obo_perms) || []

    "runs:trigger" in perms and pipeline_in_plugin_scope?(ctx, pipeline) and
      can_operate?(snapshot, pipeline)
  end

  def can_operate?(%{method: "plugin_key"}, _pipeline), do: false

  def can_operate?(ctx, pipeline) when is_map(pipeline) do
    cond do
      bypass?(ctx) ->
        true

      is_list(operate_roles(pipeline)) ->
        role_allowed?(roles(ctx), operate_roles(pipeline), false)

      true ->
        global_operate?(ctx)
    end
  end

  def can_operate?(_, _), do: false

  def listed_operate_role?(%{method: "plugin_key", obo_snapshot: snapshot} = ctx)
      when is_map(snapshot) do
    perms = Map.get(ctx, :obo_perms) || []
    "runs:trigger" in perms and listed_operate_role?(snapshot)
  end

  def listed_operate_role?(%{method: "plugin_key"}), do: false

  def listed_operate_role?(ctx) when is_map(ctx) do
    if bypass?(ctx) do
      true
    else
      user_roles = roles(ctx)

      WallyWest.list_pipelines()
      |> Enum.any?(fn pipeline ->
        case operate_roles(pipeline) do
          list when is_list(list) -> Enum.any?(user_roles, &(&1 in list))
          _ -> false
        end
      end)
    end
  end

  def listed_operate_role?(_), do: false

  def visible_pipelines(ctx) do
    WallyWest.list_pipelines()
    |> Enum.filter(&can_read?(ctx, &1))
  end

  def readable_pipeline(ctx, id) when is_binary(id) do
    case WallyWest.get_pipeline(id) do
      nil ->
        {:error, :not_found}

      pipeline ->
        if can_read?(ctx, pipeline), do: {:ok, pipeline}, else: {:error, :not_found}
    end
  end

  def readable_pipeline(_, _), do: {:error, :not_found}

  def authorize_operate(ctx, pipeline) when is_map(pipeline) do
    cond do
      not can_read?(ctx, pipeline) -> {:error, :not_found}
      not can_operate?(ctx, pipeline) -> {:error, :forbidden}
      true -> :ok
    end
  end

  def authorize_operate(_, _), do: {:error, :not_found}

  def pipeline_id_of(payload) when is_map(payload) do
    Map.get(payload, :pipeline_id) || Map.get(payload, "pipeline_id") ||
      pipeline_event_id(payload)
  end

  def pipeline_id_of(_), do: nil

  def sse_allowed?(ctx, event_type, _payload)
      when event_type in [
             "system_storage_updated",
             "system_ui_updated",
             "mcp_config_updated"
           ] do
    cond do
      not is_map(ctx) ->
        false

      bypass?(ctx) ->
        true

      (Map.get(ctx, :method) || Map.get(ctx, "method")) in [
        "salus_session",
        "salus_bearer",
        "oidc_bearer"
      ] ->
        user_roles = roles(ctx)

        Enum.any?(user_roles, &(&1 in ["iam:admin", "wally:admin", "wally:vault:manage"]))

      true ->
        false
    end
  end

  def sse_allowed?(ctx, event_type, payload) do
    pipeline_id =
      if event_type == "pipeline_updated" do
        Map.get(payload, :id) || Map.get(payload, "id")
      else
        pipeline_id_of(payload)
      end

    case pipeline_id do
      id when is_binary(id) and id != "" ->
        case WallyWest.get_pipeline(id) do
          nil -> true
          pipeline -> can_read?(ctx, pipeline)
        end

      _ ->
        true
    end
  end

  defp pipeline_event_id(payload) do
    if Map.has_key?(payload, :steps) or Map.has_key?(payload, "steps") do
      Map.get(payload, :id) || Map.get(payload, "id")
    else
      nil
    end
  end

  defp read_roles(pipeline), do: acl_list(pipeline, :read, "read")
  defp operate_roles(pipeline), do: acl_list(pipeline, :operate, "operate")

  defp acl_list(pipeline, atom_key, string_key) do
    acl = Map.get(pipeline, :acl) || Map.get(pipeline, "acl")

    case acl do
      acl when is_map(acl) ->
        case Map.get(acl, atom_key) || Map.get(acl, string_key) do
          list when is_list(list) -> list
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp role_allowed?(_roles, nil, true), do: true
  defp role_allowed?(_roles, nil, false), do: true

  defp role_allowed?(roles, list, _unrestricted_if_nil) when is_list(list) do
    Enum.any?(roles, &(&1 in list))
  end

  defp global_operate?(ctx) do
    roles = roles(ctx)

    Enum.any?(
      roles,
      &(&1 in [
          "iam:admin",
          "wally:admin",
          "wally:operator",
          "wally:runs:trigger",
          "wally:runs:approve",
          "wally:pipelines:write"
        ])
    )
  end

  defp admin_role?(roles) do
    "wally:admin" in roles or "iam:admin" in roles
  end

  defp roles(%{principal: %{"direct_roles" => roles}}) when is_list(roles) do
    Enum.map(roles, &to_string/1)
  end

  defp roles(%{principal: %{direct_roles: roles}}) when is_list(roles) do
    Enum.map(roles, &to_string/1)
  end

  defp roles(_), do: []

  defp pipeline_in_plugin_scope?(ctx, pipeline) do
    scope = get_in(ctx, [:principal, "pipeline_scope"])
    pid = Map.get(pipeline, :id) || Map.get(pipeline, "id")

    cond do
      scope == "all" -> true
      is_list(scope) and is_binary(pid) -> pid in scope
      true -> false
    end
  end
end
