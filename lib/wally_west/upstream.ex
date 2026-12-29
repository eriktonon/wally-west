defmodule WallyWest.Upstream do
  @moduledoc """
  Grafo aditivo `on.pipeline`: origem por id ou nome, ciclo e teto de profundidade.
  Pipeline sem o campo não entra no grafo.
  """

  @max_depth 8

  def max_depth, do: @max_depth

  def spec(pipeline) when is_map(pipeline) do
    spec_from_on(Map.get(pipeline, :on) || Map.get(pipeline, "on"))
  end

  def spec(_), do: nil

  def spec_from_on(on) when is_map(on) and not is_struct(on) do
    raw = Map.get(on, "pipeline") || Map.get(on, :pipeline)

    case raw do
      %{"id" => id, "status" => status} when is_binary(id) and is_binary(status) ->
        %{id: String.trim(id), status: status}

      %{id: id, status: status} when is_binary(id) and is_binary(status) ->
        %{id: String.trim(id), status: status}

      _ ->
        nil
    end
  end

  def spec_from_on(_), do: nil

  def resolve(ref) when is_binary(ref) do
    trimmed = String.trim(ref)

    WallyWest.Queue.list_pipelines()
    |> Enum.find(&(&1.id == trimmed))
  end

  def resolve(_), do: nil

  def consumers_of(origin) when is_map(origin) do
    origin_id = Map.get(origin, :id)

    WallyWest.Queue.list_pipelines()
    |> Enum.filter(fn pipeline ->
      pipeline.id != origin_id and
        listens_to?(pipeline, origin_id) and
        consumer_authorized_for_origin?(pipeline, origin)
    end)
  end

  def consumers_of(_), do: []

  def assert_gitops_save(pipeline, dag) when is_map(pipeline) and is_map(dag) do
    with :ok <- assert_save(pipeline.id, dag.name, dag.on) do
      case spec_from_on(dag.on) do
        nil ->
          :ok

        %{id: ref} ->
          case resolve(ref) do
            nil ->
              {:error, :unknown_upstream}

            origin ->
              if gitops_link_authorized?(pipeline, origin) do
                :ok
              else
                {:error, :unknown_upstream}
              end
          end
      end
    end
  end

  def gitops_link_authorized?(pipeline, origin) when is_map(pipeline) and is_map(origin) do
    if is_nil(Map.get(origin, :acl)) do
      true
    else
      pre_linked? =
        case spec(pipeline) do
          %{id: current_ref} -> current_ref == origin.id
          _ -> false
        end

      pre_linked? or
        acl_subset_of_origin_operate?(Map.get(pipeline, :acl), Map.get(origin, :acl))
    end
  end

  defp consumer_authorized_for_origin?(consumer, origin) do
    cond do
      is_nil(Map.get(origin, :acl)) ->
        true

      Map.get(consumer, :origin) not in [:git, "git"] ->
        true

      WallyWest.Queue.gitops_authorized_upstream(consumer.id) == origin.id ->
        true

      acl_subset_of_origin_operate?(Map.get(consumer, :acl), Map.get(origin, :acl)) ->
        true

      true ->
        false
    end
  end

  def acl_subset_of_origin_operate?(consumer_acl, origin_acl)
      when is_map(consumer_acl) and is_map(origin_acl) do
    origin_op = acl_role_list(origin_acl, :operate, "operate")
    cons_read = acl_role_list(consumer_acl, :read, "read")
    cons_op = acl_role_list(consumer_acl, :operate, "operate")

    if origin_op != [] and cons_read != [] and cons_op != [] do
      allowed = MapSet.new(origin_op)

      MapSet.subset?(MapSet.new(cons_read), allowed) and
        MapSet.subset?(MapSet.new(cons_op), allowed)
    else
      false
    end
  end

  def acl_subset_of_origin_operate?(_, _), do: false

  defp acl_role_list(acl, atom_key, str_key) when is_map(acl) do
    case Map.get(acl, atom_key) || Map.get(acl, str_key) do
      roles when is_list(roles) -> Enum.filter(roles, &(is_binary(&1) and &1 != ""))
      _ -> []
    end
  end

  def assert_save(pipeline_id, name, on) do
    case spec_from_on(on) do
      nil ->
        :ok

      %{id: ref} ->
        cond do
          self_ref?(pipeline_id, ref) ->
            {:error, :pipeline_cycle}

          true ->
            case resolve(ref) do
              nil ->
                {:error, :unknown_upstream}

              origin ->
                if origin.id == pipeline_id do
                  {:error, :pipeline_cycle}
                else
                  check_graph(pipeline_id, name, origin)
                end
            end
        end
    end
  end

  defp listens_to?(pipeline, origin_id) when is_binary(origin_id) do
    case spec(pipeline) do
      %{id: ref, status: "success"} ->
        ref == origin_id

      _ ->
        false
    end
  end

  defp listens_to?(_, _), do: false

  defp self_ref?(pipeline_id, ref) do
    is_binary(pipeline_id) and ref == pipeline_id
  end

  defp check_graph(pipeline_id, name, origin) do
    pipelines = WallyWest.Queue.list_pipelines()
    saved_key = if is_binary(pipeline_id), do: pipeline_id, else: "new:" <> to_string(name)

    edges =
      pipelines
      |> Enum.reject(fn pipeline -> is_binary(pipeline_id) and pipeline.id == pipeline_id end)
      |> Enum.reduce(%{}, fn pipeline, acc ->
        case spec(pipeline) do
          %{id: ref} ->
            case resolve_in(pipelines, ref) do
              %{id: upstream_id} -> Map.put(acc, pipeline.id, upstream_id)
              _ -> acc
            end

          _ ->
            acc
        end
      end)
      |> Map.put(saved_key, origin.id)

    nodes =
      pipelines
      |> Enum.map(& &1.id)
      |> Kernel.++([saved_key, origin.id])
      |> Enum.uniq()

    cond do
      Enum.any?(nodes, &cycle?(edges, &1, MapSet.new())) ->
        {:error, :pipeline_cycle}

      max_depth_of(edges, nodes) > @max_depth ->
        {:error, :pipeline_too_deep}

      true ->
        :ok
    end
  end

  defp resolve_in(pipelines, ref) when is_binary(ref) do
    Enum.find(pipelines, &(&1.id == ref))
  end

  defp resolve_in(_, _), do: nil

  defp cycle?(edges, node, seen) do
    cond do
      MapSet.member?(seen, node) ->
        true

      true ->
        case Map.get(edges, node) do
          nil -> false
          upstream -> cycle?(edges, upstream, MapSet.put(seen, node))
        end
    end
  end

  defp max_depth_of(edges, nodes) do
    nodes
    |> Enum.map(&depth(edges, &1, MapSet.new()))
    |> Enum.max(fn -> 1 end)
  end

  defp depth(edges, node, seen) do
    cond do
      MapSet.member?(seen, node) ->
        @max_depth + 1

      true ->
        case Map.get(edges, node) do
          nil ->
            1

          upstream ->
            1 + depth(edges, upstream, MapSet.put(seen, node))
        end
    end
  end
end
