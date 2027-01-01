defmodule WallyWest.Matrix do
  @moduledoc """
  Expansão determinística de `strategy.matrix` e parser estrito de subgrafos
  dinâmicos `.wally.child.json` com limites rígidos de profundidade e orçamento
  de steps por execução (`Issue #9`).

  Valores de eixos da matriz são injetados exclusivamente como variáveis de
  ambiente tipadas `WALLY_MATRIX_<UPPER_AXIS>` (UTF-8 limpo, zero bytes NUL,
  zero interpolação em strings de shell). A única substituição estrutural
  permitida ocorre em tags de roteamento `runs_on` (`${matrix.<axis>}`),
  validadas contra `^[a-z0-9][a-z0-9._:-]{0,47}$`.
  """

  @default_max_cells 256
  @min_max_cells 1
  @hard_max_cells 1024

  @default_max_run_steps 500
  @min_max_run_steps 64
  @hard_max_run_steps 2000

  @max_dynamic_depth 2
  @max_child_manifest_bytes 262_144
  @max_scalar_bytes 4096
  @max_runs_on_tags 16

  @axis_regex ~r/\A[A-Za-z_][A-Za-z0-9_]{0,47}\z/
  @step_key_regex ~r/\A[a-z0-9][a-z0-9_-]{0,62}\z/
  @runs_on_tag_regex ~r/\A[a-z0-9][a-z0-9._:-]{0,47}\z/
  @matrix_placeholder_regex ~r/\$\{matrix\.([A-Za-z_][A-Za-z0-9_]{0,47})\}/

  @allowed_strategy_keys MapSet.new(~w(matrix include exclude fail_fast max_parallel))

  @spec max_cells() :: pos_integer()
  def max_cells do
    raw =
      case Application.get_env(:wally_west, :max_matrix_cells) do
        n when is_integer(n) -> n
        val when is_binary(val) and val != "" -> val
        _ -> System.get_env("WALLY_MAX_MATRIX_CELLS")
      end

    parse_clamped_int(raw, @default_max_cells, @min_max_cells, @hard_max_cells)
  end

  @spec max_total_steps_per_run() :: pos_integer()
  def max_total_steps_per_run do
    raw =
      case Application.get_env(:wally_west, :max_run_steps) do
        n when is_integer(n) -> n
        val when is_binary(val) and val != "" -> val
        _ -> System.get_env("WALLY_MAX_RUN_STEPS")
      end

    parse_clamped_int(raw, @default_max_run_steps, @min_max_run_steps, @hard_max_run_steps)
  end

  @spec max_dynamic_depth() :: pos_integer()
  def max_dynamic_depth, do: @max_dynamic_depth

  @spec validate_strategy(term()) :: {:ok, map() | nil} | {:error, atom()}
  def validate_strategy(raw), do: parse_strategy(raw)

  @spec parse_strategy(term()) :: {:ok, map() | nil} | {:error, atom()}
  def parse_strategy(nil), do: {:ok, nil}

  def parse_strategy(raw) when is_map(raw) and not is_struct(raw) do
    with :ok <- strategy_keys_ok(raw),
         {:ok, raw_matrix} <- fetch_matrix_map(raw),
         {:ok, nested_inc} <- parse_cell_list(opt_field(raw_matrix, "include", :include)),
         {:ok, top_inc} <- parse_cell_list(opt_field(raw, "include", :include)),
         {:ok, nested_exc} <- parse_cell_list(opt_field(raw_matrix, "exclude", :exclude)),
         {:ok, top_exc} <- parse_cell_list(opt_field(raw, "exclude", :exclude)),
         {:ok, axes_map} <- parse_axes_map(raw_matrix),
         {:ok, fail_fast} <- parse_fail_fast(opt_field(raw, "fail_fast", :fail_fast)),
         {:ok, max_parallel} <- parse_max_parallel(opt_field(raw, "max_parallel", :max_parallel)),
         strategy = %{
           matrix: axes_map,
           include: nested_inc ++ top_inc,
           exclude: nested_exc ++ top_exc,
           fail_fast: fail_fast,
           max_parallel: max_parallel
         },
         {:ok, _cells} <- compute_cells(strategy) do
      {:ok, strategy}
    end
  end

  def parse_strategy(_), do: {:error, :invalid_matrix}

  @spec compute_cells(map()) :: {:ok, [map()]} | {:error, atom()}
  def compute_cells(%{matrix: axes_map, include: inc_list, exclude: exc_list})
      when is_map(axes_map) and is_list(inc_list) and is_list(exc_list) do
    limit = max_cells()
    raw_cap = max(limit * 32, 8_192)

    with {:ok, base_cells} <- build_cartesian_product(axes_map, raw_cap) do
      filtered =
        Enum.reject(base_cells, fn cell ->
          Enum.any?(exc_list, &cell_matches_filter?(cell, &1))
        end)

      merged = apply_includes(filtered, Map.keys(axes_map), inc_list)
      deduped = deduplicate_cells(merged)

      cond do
        deduped == [] ->
          {:error, :matrix_empty}

        length(deduped) > limit ->
          {:error, :matrix_too_large}

        true ->
          {:ok, deduped}
      end
    end
  end

  def compute_cells(raw) when is_map(raw) do
    with {:ok, parsed} when is_map(parsed) <- parse_strategy(raw) do
      compute_cells(parsed)
    else
      {:ok, nil} -> {:ok, []}
      {:error, _} = err -> err
    end
  end

  def compute_cells(_), do: {:error, :invalid_matrix}

  @spec scalar_to_clean_utf8(term()) :: String.t()
  def scalar_to_clean_utf8(val) do
    case coerce_clean_utf8(val) do
      {:ok, clean} -> clean
      {:error, _} -> raise ArgumentError, "invalid matrix scalar value"
    end
  end

  @spec coerce_clean_utf8(term()) :: {:ok, String.t()} | {:error, :invalid_matrix}
  def coerce_clean_utf8(val) when is_binary(val) do
    if byte_size(val) <= @max_scalar_bytes and String.valid?(val) and
         not String.contains?(val, <<0>>) do
      {:ok, val}
    else
      {:error, :invalid_matrix}
    end
  end

  def coerce_clean_utf8(true), do: {:ok, "true"}
  def coerce_clean_utf8(false), do: {:ok, "false"}
  def coerce_clean_utf8(val) when is_integer(val), do: {:ok, Integer.to_string(val)}
  def coerce_clean_utf8(val) when is_float(val), do: {:ok, Float.to_string(val)}

  def coerce_clean_utf8(list) when is_list(list) and list != [] do
    Enum.reduce_while(list, {:ok, []}, fn item, {:ok, acc} ->
      if is_binary(item) do
        case coerce_clean_utf8(item) do
          {:ok, s} -> {:cont, {:ok, [s | acc]}}
          err -> {:halt, err}
        end
      else
        {:halt, {:error, :invalid_matrix}}
      end
    end)
    |> case do
      {:ok, rev} -> {:ok, rev |> Enum.reverse() |> Enum.join(",")}
      err -> err
    end
  end

  def coerce_clean_utf8(_), do: {:error, :invalid_matrix}

  @spec resolve_cell_runs_on([String.t()] | nil, map()) ::
          {:ok, [String.t()]} | {:error, :invalid_runs_on}
  def resolve_cell_runs_on(base_runs_on, cell_map) when is_map(cell_map) do
    raw_tags = if is_list(base_runs_on), do: base_runs_on, else: []

    has_placeholder? =
      Enum.any?(raw_tags, fn t ->
        is_binary(t) and Regex.match?(@matrix_placeholder_regex, t)
      end)

    cond do
      has_placeholder? ->
        expand_runs_on_placeholders(raw_tags, cell_map)

      Map.has_key?(cell_map, "runs_on") ->
        case normalize_runs_on_cell_value(Map.get(cell_map, "runs_on")) do
          {:ok, cell_tags} ->
            validate_resolved_runs_on(Enum.uniq(raw_tags ++ cell_tags))

          {:error, _} = err ->
            err
        end

      true ->
        validate_resolved_runs_on(raw_tags)
    end
  end

  @spec contains_matrix_placeholder?(String.t()) :: boolean()
  def contains_matrix_placeholder?(tag) when is_binary(tag) do
    Regex.match?(@matrix_placeholder_regex, tag)
  end

  def contains_matrix_placeholder?(_), do: false

  @spec expand_steps([map()]) :: {:ok, [map()]} | {:error, atom()}
  def expand_steps(steps) when is_list(steps) do
    max_total = max_total_steps_per_run()

    if not Enum.any?(steps, &step_has_strategy?/1) do
      if length(steps) <= max_total do
        {:ok, steps}
      else
        {:error, :matrix_too_large}
      end
    else
      reserved_keys =
        steps
        |> Enum.reject(&step_has_strategy?/1)
        |> Enum.map(&step_key/1)
        |> Enum.reject(&is_nil/1)
        |> MapSet.new()

      pass1 =
        Enum.reduce_while(steps, {:ok, {[], %{}, reserved_keys}}, fn step,
                                                                     {:ok, {acc, keymap, used}} ->
          k = step_key(step)

          case raw_step_strategy(step) do
            nil ->
              {:cont, {:ok, {acc ++ [step], Map.put(keymap, k, [k]), MapSet.put(used, k)}}}

            raw_strat ->
              case expand_single_matrix_step(step, raw_strat, used, length(acc), max_total) do
                {:ok, cell_steps, cell_keys, next_used} ->
                  next_acc = acc ++ cell_steps
                  next_keymap = Map.put(keymap, k, cell_keys)
                  {:cont, {:ok, {next_acc, next_keymap, next_used}}}

                {:error, _} = err ->
                  {:halt, err}
              end
          end
        end)

      case pass1 do
        {:ok, {expanded, keymap, _used}} ->
          if length(expanded) > max_total do
            {:error, :matrix_too_large}
          else
            rewritten =
              Enum.map(expanded, fn step ->
                new_needs =
                  step
                  |> step_needs()
                  |> Enum.flat_map(&Map.get(keymap, &1, [&1]))
                  |> Enum.uniq()

                Map.put(step, :needs, new_needs)
              end)

            {:ok, rewritten}
          end

        {:error, _} = err ->
          err
      end
    end
  end

  def expand_steps(_), do: {:error, :invalid_pipeline}

  @spec parse_dynamic_child_steps(term(), map(), map() | nil, map() | nil) ::
          {:ok, [map()]} | {:error, atom()}
  def parse_dynamic_child_steps(raw_json_or_map, parent_job, trigger, pipeline \\ nil)

  def parse_dynamic_child_steps(raw_json_or_map, parent_job, trigger, pipeline)
      when is_map(parent_job) do
    existing_steps = resolve_existing_steps(trigger, pipeline)
    parent_key = step_or_job_key(parent_job)
    parent_step = find_parent_step(parent_key, existing_steps, pipeline, parent_job)

    cond do
      not is_binary(parent_key) or parent_key == "" or is_nil(parent_step) ->
        {:error, :dynamic_steps_not_allowed}

      not allow_dynamic_steps?(parent_step) ->
        {:error, :dynamic_steps_not_allowed}

      fork_trigger?(trigger) ->
        {:error, :fork_dynamic_steps_forbidden}

      parent_dynamic_depth(parent_step, parent_job) >= @max_dynamic_depth ->
        {:error, :dynamic_dag_too_deep}

      true ->
        parent_depth = parent_dynamic_depth(parent_step, parent_job)

        with {:ok, child_steps_raw} <- decode_child_steps_payload(raw_json_or_map),
             {:ok, expanded_children} <-
               validate_and_expand_child_steps(child_steps_raw, existing_steps, parent_key),
             :ok <- check_dynamic_step_budget(existing_steps, expanded_children),
             tagged = tag_dynamic_children(expanded_children, parent_key, parent_depth + 1),
             :ok <- validate_combined_run_dag(existing_steps, tagged) do
          {:ok, tagged}
        end
    end
  end

  def parse_dynamic_child_steps(_, _, _, _), do: {:error, :dynamic_steps_not_allowed}

  # --- Private: Strategy Parsing & Cartesian Cells ---

  defp strategy_keys_ok(raw) do
    unknown? =
      raw
      |> Map.keys()
      |> Enum.map(&to_string/1)
      |> Enum.any?(fn k -> not MapSet.member?(@allowed_strategy_keys, k) end)

    if unknown?, do: {:error, :invalid_matrix}, else: :ok
  end

  defp fetch_matrix_map(raw) do
    case opt_field(raw, "matrix", :matrix) do
      m when is_map(m) and not is_struct(m) -> {:ok, m}
      _ -> {:error, :invalid_matrix}
    end
  end

  defp parse_axes_map(raw_matrix) do
    axes_entries =
      Enum.reject(raw_matrix, fn {k, _v} ->
        to_string(k) in ["include", "exclude"]
      end)

    Enum.reduce_while(axes_entries, {:ok, %{}}, fn {raw_axis, raw_vals}, {:ok, acc} ->
      axis = to_string(raw_axis)

      cond do
        not Regex.match?(@axis_regex, axis) ->
          {:halt, {:error, :invalid_matrix}}

        raw_vals == [] ->
          {:halt, {:error, :matrix_empty}}

        not is_list(raw_vals) ->
          {:halt, {:error, :invalid_matrix}}

        true ->
          case validate_axis_values(axis, raw_vals) do
            {:ok, clean_vals} -> {:cont, {:ok, Map.put(acc, axis, clean_vals)}}
            {:error, _} = err -> {:halt, err}
          end
      end
    end)
  end

  defp validate_axis_values(axis, vals) do
    Enum.reduce_while(vals, {:ok, []}, fn v, {:ok, acc} ->
      if valid_cell_value?(axis, v) do
        {:cont, {:ok, [v | acc]}}
      else
        {:halt, {:error, :invalid_matrix}}
      end
    end)
    |> case do
      {:ok, rev} -> {:ok, Enum.reverse(rev)}
      err -> err
    end
  end

  defp parse_cell_list(nil), do: {:ok, []}
  defp parse_cell_list([]), do: {:ok, []}

  defp parse_cell_list(list) when is_list(list) do
    Enum.reduce_while(list, {:ok, []}, fn item, {:ok, acc} ->
      case validate_cell_map(item) do
        {:ok, clean_map} -> {:cont, {:ok, [clean_map | acc]}}
        {:error, _} = err -> {:halt, err}
      end
    end)
    |> case do
      {:ok, rev} -> {:ok, Enum.reverse(rev)}
      err -> err
    end
  end

  defp parse_cell_list(_), do: {:error, :invalid_matrix}

  defp validate_cell_map(item) when is_map(item) and not is_struct(item) and map_size(item) > 0 do
    Enum.reduce_while(item, {:ok, %{}}, fn {raw_k, raw_v}, {:ok, acc} ->
      k = to_string(raw_k)

      if Regex.match?(@axis_regex, k) and valid_cell_value?(k, raw_v) do
        {:cont, {:ok, Map.put(acc, k, raw_v)}}
      else
        {:halt, {:error, :invalid_matrix}}
      end
    end)
  end

  defp validate_cell_map(_), do: {:error, :invalid_matrix}

  defp valid_cell_value?("runs_on", list) when is_list(list) and list != [] do
    length(list) <= @max_runs_on_tags and
      Enum.all?(list, fn item ->
        is_binary(item) and match?({:ok, _}, coerce_clean_utf8(item))
      end)
  end

  defp valid_cell_value?(_axis, val) when is_binary(val) do
    match?({:ok, _}, coerce_clean_utf8(val))
  end

  defp valid_cell_value?(_axis, val)
       when is_integer(val) or is_float(val) or is_boolean(val),
       do: true

  defp valid_cell_value?(_, _), do: false

  defp parse_fail_fast(nil), do: {:ok, true}
  defp parse_fail_fast(flag) when is_boolean(flag), do: {:ok, flag}
  defp parse_fail_fast(_), do: {:error, :invalid_matrix}

  defp parse_max_parallel(nil), do: {:ok, nil}

  defp parse_max_parallel(n) when is_integer(n) and n >= 1 and n <= @hard_max_cells,
    do: {:ok, n}

  defp parse_max_parallel(n) when is_integer(n) and n > @hard_max_cells,
    do: {:ok, @hard_max_cells}

  defp parse_max_parallel(_), do: {:error, :invalid_matrix}

  defp build_cartesian_product(axes_map, _raw_cap) when map_size(axes_map) == 0, do: {:ok, []}

  defp build_cartesian_product(axes_map, raw_cap) do
    sorted_axes = axes_map |> Map.keys() |> Enum.sort()

    total_combinations =
      Enum.reduce_while(sorted_axes, 1, fn axis, acc ->
        next = acc * length(Map.fetch!(axes_map, axis))
        if next > raw_cap, do: {:halt, :overflow}, else: {:cont, next}
      end)

    case total_combinations do
      :overflow ->
        {:error, :matrix_too_large}

      _ ->
        cells =
          Enum.reduce(sorted_axes, [%{}], fn axis, acc ->
            vals = Map.fetch!(axes_map, axis)

            for cell <- acc, val <- vals do
              Map.put(cell, axis, val)
            end
          end)

        {:ok, cells}
    end
  end

  defp cell_matches_filter?(cell, filter_map) when map_size(filter_map) > 0 do
    Enum.all?(filter_map, fn {k, v} ->
      Map.has_key?(cell, k) and Map.get(cell, k) === v
    end)
  end

  defp cell_matches_filter?(_, _), do: false

  defp apply_includes(base_cells, axis_keys, []) when is_list(axis_keys), do: base_cells

  defp apply_includes(base_cells, [], inc_list) do
    base_cells ++ inc_list
  end

  defp apply_includes(base_cells, axis_keys, inc_list) do
    axis_set = MapSet.new(axis_keys)
    indexed_originals = Enum.with_index(base_cells)

    {enriched_map, appended} =
      Enum.reduce(
        inc_list,
        {Map.new(indexed_originals, fn {c, i} -> {i, c} end), []},
        fn inc_item, {curr_by_idx, extra_acc} ->
          shared_axis_pairs =
            Enum.filter(inc_item, fn {k, _v} -> MapSet.member?(axis_set, k) end)

          extra_pairs =
            Enum.reject(inc_item, fn {k, _v} -> MapSet.member?(axis_set, k) end)

          matching_indices =
            if shared_axis_pairs == [] do
              []
            else
              indexed_originals
              |> Enum.filter(fn {orig_cell, _idx} ->
                Enum.all?(shared_axis_pairs, fn {ak, av} -> Map.get(orig_cell, ak) === av end)
              end)
              |> Enum.map(&elem(&1, 1))
            end

          cond do
            matching_indices == [] ->
              {curr_by_idx, extra_acc ++ [inc_item]}

            extra_pairs == [] ->
              {curr_by_idx, extra_acc}

            true ->
              Enum.reduce(matching_indices, {curr_by_idx, extra_acc}, fn idx, {m_acc, e_acc} ->
                current_cell = Map.fetch!(m_acc, idx)
                orig_cell = elem(Enum.at(indexed_originals, idx), 0)

                conflict? =
                  Enum.any?(extra_pairs, fn {ek, ev} ->
                    Map.has_key?(current_cell, ek) and Map.get(current_cell, ek) !== ev
                  end)

                if conflict? do
                  {m_acc, e_acc ++ [Map.merge(orig_cell, inc_item)]}
                else
                  {Map.put(m_acc, idx, Map.merge(current_cell, inc_item)), e_acc}
                end
              end)
          end
        end
      )

    ordered_enriched =
      0..(length(base_cells) - 1)//1
      |> Enum.map(&Map.fetch!(enriched_map, &1))

    ordered_enriched ++ appended
  end

  defp deduplicate_cells(cells) do
    Enum.uniq_by(cells, fn cell ->
      cell
      |> Enum.sort_by(fn {k, _v} -> to_string(k) end)
      |> Enum.map(fn {k, v} -> {to_string(k), v} end)
    end)
  end

  # --- Private: Step Expansion ---

  defp expand_single_matrix_step(step, raw_strat, used_keys, current_count, max_total) do
    with {:ok, strategy} when is_map(strategy) <- normalize_existing_or_parse_strategy(raw_strat),
         {:ok, cells} <- compute_cells(strategy) do
      total_cells = length(cells)

      if current_count + total_cells > max_total do
        {:error, :matrix_too_large}
      else
        base_key = step_key(step)
        base_name = step_name(step) || base_key
        base_env = step_env(step)
        base_runs_on = step_runs_on(step)

        cells
        |> Enum.with_index(0)
        |> Enum.reduce_while({:ok, {[], [], used_keys}}, fn {cell_map, idx},
                                                            {:ok, {s_acc, k_acc, u_acc}} ->
          with {:ok, matrix_env, matrix_values} <- build_cell_env_and_values(cell_map),
               {:ok, resolved_runs_on} <- resolve_cell_runs_on(base_runs_on, cell_map) do
            cell_key = build_cell_key(base_key, idx, cell_map, u_acc)
            label = format_cell_label(cell_map)
            display_name = String.slice("#{base_name} [#{label}]", 0, 80)
            merged_env = Map.merge(base_env, matrix_env)

            expanded_step =
              step
              |> Map.drop(["strategy", :strategy])
              |> Map.put(:key, cell_key)
              |> Map.put(:name, display_name)
              |> Map.put(:env, merged_env)
              |> Map.put(:runs_on, resolved_runs_on)
              |> Map.put(:strategy, nil)
              |> Map.put(:matrix_group, base_key)
              |> Map.put(:matrix_index, idx)
              |> Map.put(:matrix_total, total_cells)
              |> Map.put(:matrix_values, matrix_values)
              |> Map.put(:matrix_fail_fast, strategy.fail_fast)
              |> Map.put(:matrix_max_parallel, strategy.max_parallel)

            {:cont,
             {:ok, {s_acc ++ [expanded_step], k_acc ++ [cell_key], MapSet.put(u_acc, cell_key)}}}
          else
            {:error, _} = err ->
              {:halt, err}
          end
        end)
        |> case do
          {:ok, {cell_steps, cell_keys, next_used}} ->
            {:ok, cell_steps, cell_keys, next_used}

          {:error, _} = err ->
            err
        end
      end
    end
  end

  defp normalize_existing_or_parse_strategy(
         %{matrix: m, include: i, exclude: e, fail_fast: ff, max_parallel: mp} = strat
       )
       when is_map(m) and is_list(i) and is_list(e) and is_boolean(ff) and
              (is_nil(mp) or (is_integer(mp) and mp >= 1)) do
    parse_strategy(strat)
  end

  defp normalize_existing_or_parse_strategy(raw), do: parse_strategy(raw)

  defp build_cell_env_and_values(cell_map) do
    cell_map
    |> Enum.sort_by(fn {k, _v} -> to_string(k) end)
    |> Enum.reduce_while({:ok, {%{}, %{}}}, fn {raw_k, raw_v}, {:ok, {env_acc, val_acc}} ->
      axis = to_string(raw_k)

      if Regex.match?(@axis_regex, axis) do
        case coerce_clean_utf8(raw_v) do
          {:ok, str_val} ->
            env_key = "WALLY_MATRIX_" <> String.upcase(axis)
            {:cont, {:ok, {Map.put(env_acc, env_key, str_val), Map.put(val_acc, axis, str_val)}}}

          {:error, _} = err ->
            {:halt, err}
        end
      else
        {:halt, {:error, :invalid_matrix}}
      end
    end)
    |> case do
      {:ok, {env_acc, val_acc}} -> {:ok, env_acc, val_acc}
      {:error, _} = err -> err
    end
  end

  defp build_cell_key(base_key, idx, cell_map, used_keys) do
    slug =
      cell_map
      |> Enum.sort_by(fn {k, _v} -> to_string(k) end)
      |> Enum.map_join("-", fn {_k, v} ->
        case coerce_clean_utf8(v) do
          {:ok, s} -> s
          _ -> ""
        end
      end)
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/, "-")
      |> String.trim("-")
      |> String.slice(0, 24)
      |> String.trim_trailing("-")

    candidate =
      if slug == "" do
        "#{base_key}__m#{idx}"
      else
        "#{base_key}__m#{idx}_#{slug}"
      end

    if String.length(candidate) <= 63 and Regex.match?(@step_key_regex, candidate) and
         not MapSet.member?(used_keys, candidate) do
      candidate
    else
      fallback_cell_key(base_key, idx, cell_map, used_keys, 0)
    end
  end

  defp fallback_cell_key(base_key, idx, cell_map, used_keys, salt) do
    hash =
      :crypto.hash(:sha256, "#{base_key}:#{idx}:#{salt}:#{inspect(cell_map)}")
      |> Base.encode16(case: :lower)
      |> binary_part(0, 8)

    idx_str = Integer.to_string(idx)
    max_prefix = max(1, 63 - byte_size("__m_") - byte_size(idx_str) - 8)

    prefix =
      base_key
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9_-]/, "-")
      |> String.slice(0, max_prefix)
      |> String.trim_trailing("-")

    clean_prefix = if prefix == "", do: "m", else: prefix
    candidate = "#{clean_prefix}__m#{idx_str}_#{hash}"

    if MapSet.member?(used_keys, candidate) do
      fallback_cell_key(base_key, idx, cell_map, used_keys, salt + 1)
    else
      candidate
    end
  end

  defp format_cell_label(cell_map) do
    cell_map
    |> Enum.sort_by(fn {k, _v} -> to_string(k) end)
    |> Enum.map_join(", ", fn {k, v} ->
      val_str =
        case coerce_clean_utf8(v) do
          {:ok, s} -> s
          _ -> inspect(v)
        end

      "#{k}=#{val_str}"
    end)
  end

  defp expand_runs_on_placeholders(raw_tags, cell_map) do
    Enum.reduce_while(raw_tags, {:ok, []}, fn raw_tag, {:ok, acc} ->
      if is_binary(raw_tag) do
        case substitute_single_runs_on_tag(raw_tag, cell_map) do
          {:ok, expanded_list} -> {:cont, {:ok, acc ++ expanded_list}}
          {:error, _} = err -> {:halt, err}
        end
      else
        {:halt, {:error, :invalid_runs_on}}
      end
    end)
    |> case do
      {:ok, tags} -> validate_resolved_runs_on(Enum.uniq(tags))
      {:error, _} = err -> err
    end
  end

  defp substitute_single_runs_on_tag(raw_tag, cell_map) do
    case Regex.run(~r/\A\$\{matrix\.([A-Za-z_][A-Za-z0-9_]{0,47})\}\z/, raw_tag) do
      [_, only_axis] ->
        if Map.has_key?(cell_map, only_axis) do
          normalize_runs_on_cell_value(Map.get(cell_map, only_axis))
        else
          {:error, :invalid_runs_on}
        end

      _ ->
        axes_referenced =
          Regex.scan(@matrix_placeholder_regex, raw_tag)
          |> Enum.map(fn [_, ax] -> ax end)

        missing_or_list? =
          Enum.any?(axes_referenced, fn ax ->
            not Map.has_key?(cell_map, ax) or is_list(Map.get(cell_map, ax))
          end)

        if missing_or_list? do
          {:error, :invalid_runs_on}
        else
          replaced =
            Regex.replace(@matrix_placeholder_regex, raw_tag, fn _full, ax ->
              case coerce_clean_utf8(Map.get(cell_map, ax)) do
                {:ok, s} -> s
                _ -> "\0"
              end
            end)

          if String.contains?(replaced, ["${", <<0>>]) do
            {:error, :invalid_runs_on}
          else
            {:ok, [replaced]}
          end
        end
    end
  end

  defp normalize_runs_on_cell_value(val) when is_binary(val) do
    tags =
      val
      |> String.split(",")
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))

    if tags == [], do: {:error, :invalid_runs_on}, else: {:ok, tags}
  end

  defp normalize_runs_on_cell_value(list) when is_list(list) and list != [] do
    if Enum.all?(list, &is_binary/1) do
      {:ok, Enum.map(list, &String.trim/1)}
    else
      {:error, :invalid_runs_on}
    end
  end

  defp normalize_runs_on_cell_value(val) when is_integer(val) or is_boolean(val) do
    {:ok, [to_string(val)]}
  end

  defp normalize_runs_on_cell_value(_), do: {:error, :invalid_runs_on}

  defp validate_resolved_runs_on(tags) when is_list(tags) do
    if length(tags) <= @max_runs_on_tags and
         Enum.all?(tags, &(is_binary(&1) and Regex.match?(@runs_on_tag_regex, &1))) do
      {:ok, tags}
    else
      {:error, :invalid_runs_on}
    end
  end

  # --- Private: Dynamic Child Steps (.wally.child.json) ---

  defp resolve_existing_steps(trigger, pipeline) do
    trig_steps =
      if is_map(trigger) do
        Map.get(trigger, :steps) || Map.get(trigger, "steps")
      else
        nil
      end

    pipe_steps =
      if is_map(pipeline) do
        Map.get(pipeline, :steps) || Map.get(pipeline, "steps")
      else
        nil
      end

    cond do
      is_list(trig_steps) and trig_steps != [] -> trig_steps
      is_list(pipe_steps) and pipe_steps != [] -> pipe_steps
      true -> []
    end
  end

  defp find_parent_step(parent_key, existing_steps, pipeline, parent_job) do
    Enum.find(existing_steps, &(step_key(&1) == parent_key)) ||
      find_in_pipeline(parent_key, pipeline) ||
      extract_embedded_job_step(parent_job, parent_key)
  end

  defp find_in_pipeline(parent_key, pipeline) when is_map(pipeline) do
    steps = Map.get(pipeline, :steps) || Map.get(pipeline, "steps") || []
    if is_list(steps), do: Enum.find(steps, &(step_key(&1) == parent_key)), else: nil
  end

  defp find_in_pipeline(_, _), do: nil

  defp extract_embedded_job_step(parent_job, parent_key) when is_map(parent_job) do
    case Map.get(parent_job, :step) || Map.get(parent_job, "step") do
      %{} = step -> if step_key(step) in [nil, parent_key], do: step, else: nil
      _ -> nil
    end
  end

  defp step_or_job_key(job) when is_map(job) do
    Map.get(job, :step_key) || Map.get(job, "step_key") || Map.get(job, :key) ||
      Map.get(job, "key")
  end

  defp allow_dynamic_steps?(step) when is_map(step) do
    Map.get(step, :allow_dynamic_steps, Map.get(step, "allow_dynamic_steps", false)) == true
  end

  defp fork_trigger?(trigger) when is_map(trigger) do
    WallyWest.WorkloadOidc.fork_trigger?(trigger)
  end

  defp fork_trigger?(_), do: false

  defp parent_dynamic_depth(parent_step, parent_job) do
    raw =
      Map.get(parent_step, :dynamic_depth) ||
        Map.get(parent_step, "dynamic_depth") ||
        Map.get(parent_job, :dynamic_depth) ||
        Map.get(parent_job, "dynamic_depth") ||
        0

    if is_integer(raw) and raw >= 0, do: raw, else: 0
  end

  defp decode_child_steps_payload(raw) when is_binary(raw) do
    if byte_size(raw) > @max_child_manifest_bytes do
      {:error, :wally_json_too_large}
    else
      case WallyWest.Jsonc.decode(raw) do
        {:ok, decoded} when is_map(decoded) -> decode_child_steps_payload(decoded)
        _ -> {:error, :invalid_jsonc}
      end
    end
  end

  defp decode_child_steps_payload(map) when is_map(map) and not is_struct(map) do
    unwrapped =
      cond do
        is_map(Map.get(map, "pipeline")) -> Map.get(map, "pipeline")
        is_map(Map.get(map, :pipeline)) -> Map.get(map, :pipeline)
        true -> map
      end

    steps = Map.get(unwrapped, "steps", Map.get(unwrapped, :steps))

    if is_list(steps) do
      {:ok, stringify_raw_steps(steps)}
    else
      {:error, :invalid_pipeline}
    end
  end

  defp decode_child_steps_payload(_), do: {:error, :invalid_pipeline}

  defp validate_and_expand_child_steps(child_steps_raw, existing_steps, parent_key) do
    existing_keys =
      existing_steps
      |> Enum.map(&step_key/1)
      |> Enum.reject(&is_nil/1)
      |> MapSet.new()

    raw_child_keys =
      child_steps_raw
      |> Enum.filter(&is_map/1)
      |> Enum.map(&Map.get(&1, "key"))
      |> Enum.filter(&is_binary/1)

    child_key_set = MapSet.new(raw_child_keys)

    if Enum.any?(raw_child_keys, &MapSet.member?(existing_keys, &1)) do
      {:error, :duplicate_step_key}
    else
      {sanitized_raw, external_needs_by_key} =
        split_external_existing_needs(child_steps_raw, child_key_set, existing_keys)

      with {:ok, parsed} <-
             WallyWest.Contract.parse_pipeline(%{
               "name" => "child",
               "steps" => sanitized_raw
             }),
           {:ok, expanded} <- WallyWest.Templates.expand_steps(parsed.steps) do
        if Enum.any?(expanded, &MapSet.member?(existing_keys, &1.key)) do
          {:error, :duplicate_step_key}
        else
          anchored =
            reattach_and_anchor_child_needs(
              expanded,
              external_needs_by_key,
              parent_key
            )

          {:ok, anchored}
        end
      end
    end
  end

  defp split_external_existing_needs(child_steps_raw, child_key_set, existing_keys) do
    Enum.map_reduce(child_steps_raw, %{}, fn
      %{"key" => key} = step, acc when is_binary(key) ->
        case Map.get(step, "needs") do
          needs when is_list(needs) ->
            if Enum.all?(needs, &is_binary/1) do
              {ext, int} =
                Enum.split_with(needs, fn dep ->
                  not MapSet.member?(child_key_set, dep) and MapSet.member?(existing_keys, dep)
                end)

              next_acc = if ext == [], do: acc, else: Map.put(acc, key, Enum.uniq(ext))
              {Map.put(step, "needs", int), next_acc}
            else
              {step, acc}
            end

          _ ->
            {step, acc}
        end

      other, acc ->
        {other, acc}
    end)
  end

  defp reattach_and_anchor_child_needs(expanded, external_needs_by_key, parent_key) do
    expanded_keys = MapSet.new(expanded, & &1.key)

    Enum.map(expanded, fn step ->
      origin_key =
        Map.get(step, :matrix_group) || infer_origin_key(step.key, external_needs_by_key)

      ext_needs = Map.get(external_needs_by_key, origin_key, [])
      has_internal_dep? = Enum.any?(step.needs, &MapSet.member?(expanded_keys, &1))

      merged_needs =
        if has_internal_dep? do
          step.needs
        else
          Enum.uniq(ext_needs ++ step.needs)
        end

      final_needs =
        if merged_needs == [] do
          [parent_key]
        else
          merged_needs
        end

      Map.put(step, :needs, final_needs)
    end)
  end

  defp infer_origin_key(step_key_str, external_needs_by_key) do
    if Map.has_key?(external_needs_by_key, step_key_str) do
      step_key_str
    else
      Enum.find(Map.keys(external_needs_by_key), fn k ->
        String.starts_with?(step_key_str, k <> "_")
      end)
    end
  end

  defp check_dynamic_step_budget(existing_steps, expanded_children) do
    if length(existing_steps) + length(expanded_children) <= max_total_steps_per_run() do
      :ok
    else
      {:error, :dynamic_dag_step_budget_exceeded}
    end
  end

  defp tag_dynamic_children(children, parent_key, depth) do
    Enum.map(children, fn step ->
      step
      |> Map.put(:dynamic_depth, depth)
      |> Map.put(:parent_step_key, parent_key)
    end)
  end

  defp validate_combined_run_dag(existing_steps, child_steps) do
    combined =
      Enum.map(existing_steps ++ child_steps, fn step ->
        %{
          key: step_key(step),
          needs: step_needs(step)
        }
      end)

    with :ok <- unique_combined_keys(combined),
         :ok <- known_combined_needs(combined),
         {:ok, _order} <- WallyWest.Dag.kahn(combined) do
      :ok
    end
  end

  defp unique_combined_keys(steps) do
    keys = Enum.map(steps, & &1.key)
    if length(keys) == length(Enum.uniq(keys)), do: :ok, else: {:error, :duplicate_step_key}
  end

  defp known_combined_needs(steps) do
    known = MapSet.new(steps, & &1.key)

    unknown? =
      Enum.any?(steps, fn s ->
        Enum.any?(s.needs, &(not MapSet.member?(known, &1)))
      end)

    if unknown?, do: {:error, :unknown_dependency}, else: :ok
  end

  # --- Private: Field & Value Helpers ---

  defp stringify_raw_steps(steps) do
    Enum.map(steps, &stringify_term/1)
  end

  defp stringify_term(map) when is_map(map) and not is_struct(map) do
    Map.new(map, fn {k, v} -> {to_string(k), stringify_term(v)} end)
  end

  defp stringify_term(list) when is_list(list), do: Enum.map(list, &stringify_term/1)
  defp stringify_term(val), do: val

  defp step_has_strategy?(step) when is_map(step) do
    not is_nil(raw_step_strategy(step))
  end

  defp step_has_strategy?(_), do: false

  defp raw_step_strategy(step) when is_map(step) do
    cond do
      Map.has_key?(step, :strategy) -> Map.get(step, :strategy)
      Map.has_key?(step, "strategy") -> Map.get(step, "strategy")
      true -> nil
    end
  end

  defp step_key(step) when is_map(step), do: Map.get(step, :key) || Map.get(step, "key")
  defp step_name(step) when is_map(step), do: Map.get(step, :name) || Map.get(step, "name")

  defp step_needs(step) when is_map(step) do
    case Map.get(step, :needs) || Map.get(step, "needs") do
      list when is_list(list) -> list
      _ -> []
    end
  end

  defp step_runs_on(step) when is_map(step) do
    case Map.get(step, :runs_on) || Map.get(step, "runs_on") do
      list when is_list(list) -> list
      _ -> []
    end
  end

  defp step_env(step) when is_map(step) do
    case Map.get(step, :env) || Map.get(step, "env") do
      m when is_map(m) and not is_struct(m) ->
        Map.new(m, fn {k, v} -> {to_string(k), v} end)

      _ ->
        %{}
    end
  end

  defp opt_field(map, str_key, atom_key) when is_map(map) do
    cond do
      Map.has_key?(map, str_key) -> Map.get(map, str_key)
      Map.has_key?(map, atom_key) -> Map.get(map, atom_key)
      true -> nil
    end
  end

  defp parse_clamped_int(n, _default, min_val, max_val) when is_integer(n) do
    n |> max(min_val) |> min(max_val)
  end

  defp parse_clamped_int(raw, default, min_val, max_val) when is_binary(raw) do
    case Integer.parse(String.trim(raw)) do
      {n, ""} -> parse_clamped_int(n, default, min_val, max_val)
      _ -> default
    end
  end

  defp parse_clamped_int(_, default, _min_val, _max_val), do: default
end
