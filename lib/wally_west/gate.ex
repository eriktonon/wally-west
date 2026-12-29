defmodule WallyWest.Gate do
  @moduledoc """
  Política aditiva do gate de aprovação. `approval: true` mantém o comportamento
  atual. O objeto restringe papéis Salus, impede o autor do disparo e grava prazo.
  A identidade vem da sessão ou do token, nunca do campo livre da UI.
  """

  def identity(%{method: "plugin_key", obo_snapshot: snapshot}) when is_map(snapshot) do
    identity(snapshot)
  end

  def identity(%{method: "plugin_key"}) do
    %{method: "plugin_key", principal_id: nil, email: nil, roles: []}
  end

  def identity(%{method: method, principal: principal}) do
    principal = if is_map(principal), do: principal, else: %{}

    %{
      method: stringify(method),
      principal_id: blank_to_nil(principal["principal_id"] || principal[:principal_id]),
      email: downcase_email(principal["email"] || principal[:email]),
      roles: roles_of(principal)
    }
  end

  def identity(_), do: %{method: nil, principal_id: nil, email: nil, roles: []}

  def authorize(job, ctx) when is_map(job) do
    policy = policy_for(job)
    identity = identity(ctx)

    cond do
      policy.roles != [] and not has_required_role?(identity.roles, policy.roles) ->
        {:error, :forbidden}

      policy.forbid_trigger_author and author_forbidden?(job, identity) ->
        {:error, :forbidden}

      true ->
        :ok
    end
  end

  def authorize(_, _), do: {:error, :forbidden}

  def policy_for(job) when is_map(job) do
    WallyWest.Contract.approval_policy(step_for(job))
  end

  def policy_for(_), do: WallyWest.Contract.default_approval_policy()

  def due?(job, %DateTime{} = now) when is_map(job) do
    case Map.get(job, :approval_expires_at) do
      %DateTime{} = expires_at -> DateTime.compare(expires_at, now) != :gt
      _ -> false
    end
  end

  def due?(_, _), do: false

  defp trigger_record(job) do
    case WallyWest.Queue.get_trigger(job.trigger_id) do
      trigger when is_map(trigger) -> trigger
      _ -> nil
    end
  end

  defp author_forbidden?(job, identity) do
    actor = normalize_identity(identity)
    trigger = trigger_record(job)
    trigger_kind = trigger && Map.get(trigger, :kind)
    author = normalize_identity(trigger && Map.get(trigger, :triggered_by))

    cond do
      not verifiable_identity?(actor) ->
        true

      trigger_kind == "schedule" and not verifiable_identity?(author) ->
        false

      not verifiable_identity?(author) ->
        true

      true ->
        same_author?(author, actor)
    end
  end

  defp verifiable_identity?(%{principal_id: pid, email: email}) do
    present?(pid) or present?(email)
  end

  defp verifiable_identity?(_), do: false

  defp same_author?(author, actor) when is_map(author) and is_map(actor) do
    same_principal? =
      present?(author.principal_id) and present?(actor.principal_id) and
        author.principal_id == actor.principal_id

    same_email? =
      present?(author.email) and present?(actor.email) and
        author.email == actor.email

    same_principal? or same_email?
  end

  defp same_author?(_, _), do: false

  defp has_required_role?(have, required) when is_list(have) and is_list(required) do
    Enum.any?(required, &(&1 in have))
  end

  defp has_required_role?(_, _), do: false

  defp step_for(job) do
    steps =
      case WallyWest.Queue.get_trigger(job.trigger_id) do
        %{steps: steps} when is_list(steps) and steps != [] ->
          steps

        _ ->
          case WallyWest.Queue.get_pipeline(job.pipeline_id) do
            %{steps: steps} when is_list(steps) -> steps
            _ -> []
          end
      end

    Enum.find(steps, fn step ->
      key = Map.get(step, :key) || Map.get(step, "key")
      key == job.step_key
    end)
  end

  defp normalize_identity(nil), do: nil

  defp normalize_identity(identity) when is_map(identity) do
    %{
      principal_id:
        blank_to_nil(Map.get(identity, :principal_id) || Map.get(identity, "principal_id")),
      email: downcase_email(Map.get(identity, :email) || Map.get(identity, "email"))
    }
  end

  defp normalize_identity(_), do: nil

  defp roles_of(principal) when is_map(principal) do
    roles = Map.get(principal, "direct_roles") || Map.get(principal, :direct_roles) || []

    if is_list(roles) do
      Enum.map(roles, &to_string/1)
    else
      []
    end
  end

  defp present?(value) when is_binary(value), do: String.trim(value) != ""
  defp present?(_), do: false

  defp downcase_email(value) do
    case blank_to_nil(value) do
      nil -> nil
      email -> String.downcase(email)
    end
  end

  defp blank_to_nil(value) when is_binary(value) do
    trimmed = String.trim(value)
    if trimmed == "", do: nil, else: trimmed
  end

  defp blank_to_nil(_), do: nil

  defp stringify(nil), do: nil
  defp stringify(value) when is_binary(value), do: value
  defp stringify(value), do: to_string(value)
end
