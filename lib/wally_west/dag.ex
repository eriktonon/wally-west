defmodule WallyWest.Dag do
  @moduledoc """
  Validação do grafo por Kahn. Teto de 64 steps e profundidade 16.
  """

  @max_depth 16

  def validate(steps) do
    with :ok <- unique_keys(steps),
         :ok <- known_needs(steps),
         {:ok, _order} <- kahn(steps),
         :ok <- depth_limit(steps) do
      :ok
    end
  end

  def kahn(steps) do
    keys = Enum.map(steps, & &1.key)
    incoming = Map.new(steps, fn step -> {step.key, MapSet.new(step.needs)} end)

    ready =
      incoming
      |> Enum.filter(fn {_key, needs} -> MapSet.size(needs) == 0 end)
      |> Enum.map(&elem(&1, 0))
      |> Enum.sort()

    walk(ready, incoming, dependents(steps), [])
    |> case do
      order when length(order) == length(keys) -> {:ok, order}
      _ -> {:error, :cycle}
    end
  end

  defp unique_keys(steps) do
    keys = Enum.map(steps, & &1.key)
    if length(keys) == length(Enum.uniq(keys)), do: :ok, else: {:error, :duplicate_step_key}
  end

  defp known_needs(steps) do
    known = MapSet.new(steps, & &1.key)

    unknown =
      Enum.any?(steps, fn step ->
        Enum.any?(step.needs, &(not MapSet.member?(known, &1)))
      end)

    if unknown, do: {:error, :unknown_dependency}, else: :ok
  end

  defp dependents(steps) do
    Enum.reduce(steps, %{}, fn step, acc ->
      Enum.reduce(step.needs, acc, fn need, inner ->
        Map.update(inner, need, [step.key], &[step.key | &1])
      end)
    end)
  end

  defp walk([], _incoming, _dependents, order), do: Enum.reverse(order)

  defp walk([key | rest], incoming, dependents, order) do
    {ready, incoming} =
      Enum.reduce(Map.get(dependents, key, []), {rest, incoming}, fn child, {ready, incoming} ->
        needs = Map.get(incoming, child, MapSet.new()) |> MapSet.delete(key)
        incoming = Map.put(incoming, child, needs)

        if MapSet.size(needs) == 0,
          do: {Enum.sort([child | ready]), incoming},
          else: {ready, incoming}
      end)

    walk(ready, incoming, dependents, [key | order])
  end

  defp depth_limit(steps) do
    graph = Map.new(steps, &{&1.key, &1.needs})

    Enum.reduce_while(steps, :ok, fn step, :ok ->
      case depth_of(step.key, graph, MapSet.new()) do
        {:ok, depth} when depth <= @max_depth -> {:cont, :ok}
        {:ok, _depth} -> {:halt, {:error, :too_deep}}
        {:error, _} = err -> {:halt, err}
      end
    end)
  end

  defp depth_of(key, graph, seen) do
    if MapSet.member?(seen, key) do
      {:error, :cycle}
    else
      case Map.get(graph, key, []) do
        [] ->
          {:ok, 1}

        needs ->
          Enum.reduce_while(needs, {:ok, 1}, fn need, {:ok, acc} ->
            case depth_of(need, graph, MapSet.put(seen, key)) do
              {:ok, depth} -> {:cont, {:ok, max(acc, depth + 1)}}
              {:error, _} = err -> {:halt, err}
            end
          end)
      end
    end
  end
end
