defmodule WallyWest.Templates do
  @moduledoc """
  Catálogo de templates (`kind: "template"`) e plugins customizados (`kind: "plugin"`)
  de step versionados. Cada versão publicada é imutável.
  Persistência em `templates.json` no diretório de dados, fora do DETS de pipelines.
  """

  use GenServer

  @placeholder ~r/\$\{\{\s*with\.([a-z][a-z0-9_]{0,63})\s*\}\}/
  @max_expand_depth 16
  @table :wally_west_templates

  def start_link(_opts) do
    GenServer.start_link(__MODULE__, :ok, name: __MODULE__)
  end

  def path do
    case Application.get_env(:wally_west, :templates_path) do
      custom when is_binary(custom) and custom != "" ->
        custom

      _ ->
        Path.join(data_dir(), "templates.json")
    end
  end

  def data_dir do
    store = Application.get_env(:wally_west, :store_path)

    if is_binary(store) and store != "" do
      Path.dirname(store)
    else
      "tmp"
    end
  end

  def reset do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, :reset)
    else
      :ok
    end
  end

  def publish(attrs, actor \\ "system") do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, {:publish, attrs, actor})
    else
      {:error, :not_found}
    end
  end

  def publish_plugin(attrs, actor \\ "system") do
    if Process.whereis(__MODULE__) do
      GenServer.call(__MODULE__, {:publish_plugin, attrs, actor})
    else
      {:error, :not_found}
    end
  end

  def list do
    ensure_table()

    @table
    |> :ets.tab2list()
    |> Enum.map(fn {_key, item} -> item end)
    |> Enum.filter(&(item_kind(&1) == "template"))
    |> Enum.group_by(& &1.name)
    |> Enum.map(fn {name, versions} ->
      %{
        name: name,
        versions: versions |> Enum.map(& &1.version) |> Enum.sort()
      }
    end)
    |> Enum.sort_by(& &1.name)
  end

  def get(name, version) when is_binary(name) and is_integer(version) do
    ensure_table()

    case :ets.lookup(@table, {name, version}) do
      [{{^name, ^version}, item}] ->
        if item_kind(item) == "template", do: public_template(item), else: nil

      _ ->
        nil
    end
  end

  def get(_, _), do: nil

  def list_custom_plugins do
    ensure_table()

    @table
    |> :ets.tab2list()
    |> Enum.map(fn {_key, item} -> item end)
    |> Enum.filter(&(item_kind(&1) == "plugin"))
    |> Enum.sort_by(&{&1.name, &1.version})
  end

  def get_custom_plugin(name, version) when is_binary(name) and is_integer(version) do
    ensure_table()

    case :ets.lookup(@table, {name, version}) do
      [{{^name, ^version}, item}] ->
        if item_kind(item) == "plugin", do: item, else: nil

      _ ->
        nil
    end
  end

  def get_custom_plugin(_, _), do: nil

  def lookup_uses(uses) when is_binary(uses) do
    case WallyWest.Contract.parse_uses(uses) do
      {:ok, name, version} ->
        fetch_uses_target(name, version)

      {:error, _} = err ->
        err
    end
  end

  def lookup_uses(_), do: {:error, :invalid_uses}

  @doc """
  Confere no save/lint se cada `uses` aponta para uma versão publicada (plugin built-in,
  plugin customizado, template ou ref cross-repo imutável) e se `strategy.matrix` e a
  expansão local fecham sem erro.
  """
  def assert_pipeline_steps(steps, opts \\ [])

  def assert_pipeline_steps(steps, opts) when is_list(steps) and is_list(opts) do
    if Enum.any?(steps, &(step_uses?(&1) or step_has_strategy?(&1))) do
      effective_opts =
        if Keyword.has_key?(opts, :fetcher) do
          opts
        else
          Keyword.put_new(opts, :skip_remote_fetch, true)
        end

      case expand_steps(steps, effective_opts) do
        {:ok, _} -> :ok
        {:error, _} = err -> err
      end
    else
      :ok
    end
  end

  def assert_pipeline_steps(_, _), do: {:error, :invalid_pipeline}

  @doc """
  Expande steps encadeando:
  1. Reusable Workflows cross-repo (`<provider>:<repo>/<path>@<immutable_ref>`)
  2. `strategy.matrix` (`WallyWest.Matrix.expand_steps/1`)
  3. Step Actions / Templates locais (`uses: "name@version"`).
  """
  def expand_steps(steps, opts \\ [])

  def expand_steps(steps, opts) when is_list(steps) and is_list(opts) do
    has_uses? = Enum.any?(steps, &step_uses?/1)
    has_matrix? = Enum.any?(steps, &step_has_strategy?/1)
    has_cross_repo? = Enum.any?(steps, &cross_repo_step?/1)

    if not has_uses? and not has_matrix? do
      {:ok, steps}
    else
      expanded_budget? = has_matrix? or has_cross_repo?

      max_limit =
        if expanded_budget? do
          WallyWest.Matrix.max_total_steps_per_run()
        else
          WallyWest.Contract.max_steps()
        end

      with {:ok, pre_steps} <- maybe_pre_expand_matrix_cross_repo(steps),
           {:ok, after_cross_repo} <- expand_cross_repo_stage(pre_steps, opts),
           {:ok, after_matrix} <- WallyWest.Matrix.expand_steps(after_cross_repo) do
        if Enum.any?(after_matrix, &step_uses?/1) do
          do_expand_list(after_matrix, MapSet.new(), 0, false, max_limit)
        else
          finalize_expanded_graph(after_matrix, max_limit)
        end
      end
    end
  end

  def expand_steps(_, _), do: {:error, :invalid_pipeline}

  @impl true
  def init(:ok) do
    ensure_table()
    items = load_items()
    load_table(items)
    {:ok, %{items: items}}
  end

  @impl true
  def handle_call(:reset, _from, _state) do
    _ = File.rm(path())
    load_table([])
    {:reply, :ok, %{items: []}}
  end

  def handle_call({:publish, attrs, actor}, _from, state) do
    case WallyWest.Contract.parse_template(attrs) do
      {:ok, parsed} ->
        if version_exists?(state.items, parsed.name, parsed.version) do
          {:reply, {:error, :template_version_exists}, state}
        else
          case assert_template_graph(parsed) do
            :ok ->
              item = persistable_template(parsed)
              items = state.items ++ [item]
              :ok = write_items(items)
              load_table(items)

              WallyWest.Audit.record(
                actor,
                "template.publish",
                "template",
                "#{item.name}@#{item.version}",
                nil,
                template_hash(item)
              )

              {:reply, {:ok, public_template(item)}, %{state | items: items}}

            {:error, _} = err ->
              {:reply, err, state}
          end
        end

      {:error, _} = err ->
        {:reply, err, state}
    end
  end

  def handle_call({:publish_plugin, attrs, actor}, _from, state) do
    case WallyWest.Plugins.parse_custom_plugin(attrs) do
      {:ok, parsed} ->
        if version_exists?(state.items, parsed.name, parsed.version) do
          {:reply, {:error, :plugin_version_exists}, state}
        else
          case assert_plugin_graph(parsed) do
            :ok ->
              item = persistable_plugin(parsed)
              items = state.items ++ [item]
              :ok = write_items(items)
              load_table(items)

              WallyWest.Audit.record(
                actor,
                "plugin.publish",
                "plugin",
                "#{item.name}@#{item.version}",
                nil,
                plugin_hash(item)
              )

              {:reply, {:ok, WallyWest.Plugins.public_plugin(item)}, %{state | items: items}}

            {:error, _} = err ->
              {:reply, err, state}
          end
        end

      {:error, _} = err ->
        {:reply, err, state}
    end
  end

  defp version_exists?(items, name, version) do
    WallyWest.Plugins.get_builtin(name, version) != nil or
      Enum.any?(items, &(&1.name == name and &1.version == version))
  end

  defp assert_template_graph(parsed) do
    self_ref = "#{parsed.name}@#{parsed.version}"

    if Enum.any?(parsed.steps, &(step_uses(&1) == self_ref)) do
      {:error, :template_cycle}
    else
      with :ok <- nested_uses_exist(parsed.steps, false),
           {:ok, _} <-
             do_expand_list(
               parsed.steps,
               MapSet.new([self_ref]),
               0,
               false,
               WallyWest.Contract.max_steps()
             ) do
        :ok
      end
    end
  end

  defp assert_plugin_graph(parsed) do
    self_ref = "#{parsed.name}@#{parsed.version}"

    if Enum.any?(parsed.steps, &(step_uses(&1) == self_ref)) do
      {:error, :template_cycle}
    else
      with :ok <- nested_uses_exist(parsed.steps, true),
           {:ok, _} <-
             do_expand_list(
               parsed.steps,
               MapSet.new([self_ref]),
               0,
               true,
               WallyWest.Contract.max_steps()
             ) do
        :ok
      end
    end
  end

  defp nested_uses_exist(steps, plugin_only?) do
    Enum.reduce_while(steps, :ok, fn step, :ok ->
      case step_uses(step) do
        nil ->
          {:cont, :ok}

        uses ->
          case lookup_uses(uses) do
            {:ok, target} ->
              if plugin_only? and item_kind(target) != "plugin" do
                {:halt, {:error, :plugin_raw_interpolation_forbidden}}
              else
                {:cont, :ok}
              end

            {:error, _} = err ->
              {:halt, err}
          end
      end
    end)
  end

  defp maybe_pre_expand_matrix_cross_repo(steps) do
    if Enum.any?(steps, &(step_has_strategy?(&1) and cross_repo_step?(&1))) do
      {both_steps, _} =
        Enum.split_with(steps, &(step_has_strategy?(&1) and cross_repo_step?(&1)))

      if both_steps != [] do
        masked =
          Enum.map(steps, fn step ->
            if step_has_strategy?(step) and not cross_repo_step?(step) do
              strat = Map.get(step, :strategy) || Map.get(step, "strategy")

              step
              |> Map.drop([:strategy, "strategy"])
              |> Map.put(:__deferred_strategy__, strat)
            else
              step
            end
          end)

        case WallyWest.Matrix.expand_steps(masked) do
          {:ok, expanded} ->
            restored =
              Enum.map(expanded, fn step ->
                case Map.pop(step, :__deferred_strategy__) do
                  {nil, clean} -> clean
                  {strat, clean} -> Map.put(clean, :strategy, strat)
                end
              end)

            {:ok, restored}

          {:error, _} = err ->
            err
        end
      else
        {:ok, steps}
      end
    else
      {:ok, steps}
    end
  end

  defp expand_cross_repo_stage(steps, opts) do
    if not Enum.any?(steps, &cross_repo_step?/1) do
      {:ok, steps}
    else
      skip_remote? = Keyword.get(opts, :skip_remote_fetch, false) == true

      pass1 =
        Enum.reduce_while(steps, {:ok, {[], %{}}}, fn step, {:ok, {acc, keymap}} ->
          if cross_repo_step?(step) do
            orig_key = step_key(step)

            if skip_remote? do
              case WallyWest.ReusableWorkflow.parse_ref(step_uses(step)) do
                {:ok, _} ->
                  placeholder =
                    step
                    |> Map.drop([:uses, :with, "uses", "with"])
                    |> Map.put(:commands, [":"])

                  {:cont, {:ok, {acc ++ [placeholder], Map.put(keymap, orig_key, [orig_key])}}}

                {:error, _} = err ->
                  {:halt, err}
              end
            else
              case WallyWest.ReusableWorkflow.expand_step(step, opts) do
                {:ok, remote_steps, terminal_keys} ->
                  inherited =
                    Enum.map(remote_steps, fn rs ->
                      inherit_matrix_and_dynamic_meta(rs, step)
                    end)

                  {:cont, {:ok, {acc ++ inherited, Map.put(keymap, orig_key, terminal_keys)}}}

                {:error, _} = err ->
                  {:halt, err}
              end
            end
          else
            {:cont, {:ok, {acc ++ [step], keymap}}}
          end
        end)

      case pass1 do
        {:ok, {expanded, keymap}} ->
          rewritten =
            Enum.map(expanded, fn step ->
              remap_needs(step, keymap)
            end)

          {:ok, rewritten}

        {:error, _} = err ->
          err
      end
    end
  end

  defp inherit_matrix_and_dynamic_meta(inner, caller) do
    inner
    |> inherit_optional_field(caller, :matrix_group, "matrix_group")
    |> inherit_optional_field(caller, :matrix_index, "matrix_index")
    |> inherit_optional_field(caller, :matrix_total, "matrix_total")
    |> inherit_optional_field(caller, :matrix_values, "matrix_values")
    |> inherit_optional_field(caller, :matrix_fail_fast, "matrix_fail_fast")
    |> inherit_optional_field(caller, :matrix_max_parallel, "matrix_max_parallel")
    |> inherit_optional_field(caller, :dynamic_depth, "dynamic_depth")
    |> inherit_optional_field(caller, :parent_step_key, "parent_step_key")
  end

  defp finalize_expanded_graph(expanded, max_limit) do
    cond do
      expanded == [] ->
        {:error, :empty_steps}

      length(expanded) > max_limit ->
        {:error, :too_many_steps}

      true ->
        case WallyWest.Dag.validate(expanded) do
          :ok -> {:ok, drop_uses_fields(expanded)}
          error -> error
        end
    end
  end

  defp do_expand_list(_steps, _stack, depth, _in_plugin?, _max_limit)
       when depth > @max_expand_depth,
       do: {:error, :template_cycle}

  defp do_expand_list(steps, stack, depth, in_plugin?, max_limit) do
    result =
      Enum.reduce_while(steps, {:ok, {[], %{}}}, fn step, {:ok, {acc, keymap}} ->
        remapped = remap_needs(step, keymap)

        case step_uses(remapped) do
          nil ->
            next_map = Map.put(keymap, step_key(step), [step_key(remapped)])
            {:cont, {:ok, {acc ++ [remapped], next_map}}}

          uses ->
            case expand_one(remapped, uses, stack, depth, in_plugin?, max_limit) do
              {:ok, grafted} ->
                next_map = Map.put(keymap, step_key(step), terminal_keys(grafted))
                {:cont, {:ok, {acc ++ grafted, next_map}}}

              {:error, _} = err ->
                {:halt, err}
            end
        end
      end)

    case result do
      {:ok, {expanded, _keymap}} ->
        finalize_expanded_graph(expanded, max_limit)

      error ->
        error
    end
  end

  defp expand_one(step, uses, stack, depth, in_plugin?, max_limit) do
    with {:ok, name, version} <- WallyWest.Contract.parse_uses(uses),
         :ok <- cycle_ok(uses, stack),
         {:ok, target} <- fetch_uses_target(name, version) do
      case item_kind(target) do
        "plugin" ->
          with {:ok, bound} <- WallyWest.Plugins.bind_plugin_steps(target, step_with(step)),
               {:ok, inner} <-
                 do_expand_list(bound, MapSet.put(stack, uses), depth + 1, true, max_limit) do
            graft(step, inner)
          end

        _template ->
          if in_plugin? do
            {:error, :plugin_raw_interpolation_forbidden}
          else
            with {:ok, substituted} <- substitute_steps(target.steps, step_with(step)),
                 {:ok, inner} <-
                   do_expand_list(
                     substituted,
                     MapSet.put(stack, uses),
                     depth + 1,
                     false,
                     max_limit
                   ) do
              graft(step, inner)
            end
          end
      end
    end
  end

  defp cycle_ok(uses, stack) do
    if MapSet.member?(stack, uses), do: {:error, :template_cycle}, else: :ok
  end

  defp fetch_uses_target(name, version) do
    case WallyWest.Plugins.get_builtin(name, version) do
      plugin when is_map(plugin) ->
        {:ok, plugin}

      nil ->
        ensure_table()

        case :ets.lookup(@table, {name, version}) do
          [{{^name, ^version}, item}] -> {:ok, item}
          _ -> {:error, :unknown_template}
        end
    end
  end

  defp substitute_steps(steps, with_map) when is_list(steps) do
    Enum.reduce_while(steps, {:ok, []}, fn step, {:ok, acc} ->
      case substitute_step(step, with_map) do
        {:ok, next} -> {:cont, {:ok, acc ++ [next]}}
        {:error, _} = err -> {:halt, err}
      end
    end)
  end

  defp substitute_step(step, with_map) when is_map(step) do
    commands = Map.get(step, :commands) || Map.get(step, "commands") || []

    case substitute_commands(commands, with_map) do
      {:ok, cmds} -> {:ok, Map.put(step, :commands, cmds)}
      {:error, _} = err -> err
    end
  end

  defp substitute_commands(commands, with_map) when is_list(commands) do
    Enum.reduce_while(commands, {:ok, []}, fn command, {:ok, acc} ->
      case substitute_command(command, with_map) do
        {:ok, next} -> {:cont, {:ok, acc ++ [next]}}
        {:error, _} = err -> {:halt, err}
      end
    end)
  end

  defp substitute_commands(_, _), do: {:error, :missing_template_input}

  defp substitute_command(command, with_map) when is_binary(command) do
    replaced =
      Regex.replace(@placeholder, command, fn _full, key ->
        case Map.get(with_map, key) do
          nil -> ""
          val when is_binary(val) -> val
          true -> "true"
          false -> "false"
          val -> to_string(val)
        end
      end)

    missing? =
      Regex.scan(@placeholder, command)
      |> Enum.any?(fn [_full, key] ->
        not Map.has_key?(with_map, key)
      end)

    leftover? = Regex.match?(~r/\$\{\{\s*with\./, replaced)

    cond do
      missing? or leftover? -> {:error, :missing_template_input}
      true -> {:ok, replaced}
    end
  end

  defp substitute_command(_, _), do: {:error, :missing_template_input}

  defp graft(caller, [single]) do
    grafted =
      single
      |> inherit_caller_fields(caller, true)
      |> Map.put(:key, step_key(caller))
      |> Map.put(:name, step_name(caller) || step_name(single))
      |> Map.put(:needs, step_needs(caller))
      |> Map.drop([:uses, :with, "uses", "with"])

    {:ok, [grafted]}
  end

  defp graft(caller, inner) when is_list(inner) and inner != [] do
    prefix = step_key(caller)

    mapped =
      Enum.map(inner, fn step ->
        new_key = prefixed_key(prefix, step_key(step))

        needs =
          step_needs(step)
          |> Enum.map(&prefixed_key(prefix, &1))

        step
        |> Map.put(:key, new_key)
        |> Map.put(:needs, needs)
        |> Map.drop([:uses, :with, "uses", "with"])
      end)

    keys = MapSet.new(mapped, & &1.key)

    grafted =
      Enum.map(mapped, fn step ->
        internal? = Enum.any?(step.needs, &MapSet.member?(keys, &1))
        step = inherit_caller_fields(step, caller, not internal?)

        if internal? do
          step
        else
          Map.put(step, :needs, Enum.uniq(step_needs(caller) ++ step.needs))
        end
      end)

    if Enum.all?(grafted, &key_ok?(&1.key)) do
      {:ok, grafted}
    else
      {:error, :invalid_step_key}
    end
  end

  defp graft(_, _), do: {:error, :empty_steps}

  defp inherit_caller_fields(inner, caller, root_step?) do
    inner
    |> inherit_env(caller)
    |> inherit_image_network_services(caller)
    |> inherit_source(caller)
    |> inherit_runs_on(caller)
    |> inherit_paths(caller)
    |> inherit_if(caller, root_step?)
    |> inherit_when(caller, root_step?)
    |> inherit_continue_on_error(caller)
    |> inherit_timeout(caller)
    |> inherit_optional_field(caller, :workdir, "workdir")
    |> inherit_optional_field(caller, :cache, "cache")
    |> inherit_optional_field(caller, :retry, "retry")
    |> inherit_optional_field(caller, :reports, "reports")
    |> inherit_optional_field(caller, :max_log_bytes, "max_log_bytes")
    |> inherit_optional_field(caller, :allow_dynamic_steps, "allow_dynamic_steps")
    |> inherit_optional_field(caller, :id_token, "id_token")
    |> inherit_optional_field(caller, :permissions, "permissions")
    |> inherit_optional_field(caller, :environment, "environment")
    |> inherit_optional_field(caller, :secrets, "secrets")
    |> inherit_optional_field(caller, :allowed_secrets, "allowed_secrets")
    |> inherit_matrix_and_dynamic_meta(caller)
  end

  defp inherit_when(inner, caller, true) do
    caller_when = Map.get(caller, :when) || Map.get(caller, "when")
    inner_when = Map.get(inner, :when) || Map.get(inner, "when")

    cond do
      is_map(caller_when) and is_map(inner_when) ->
        Map.put(inner, :when, Map.merge(inner_when, caller_when))

      is_map(caller_when) ->
        Map.put(inner, :when, caller_when)

      is_map(inner_when) ->
        Map.put(inner, :when, inner_when)

      true ->
        inner
    end
  end

  defp inherit_when(inner, _caller, false), do: inner

  defp inherit_env(inner, caller) do
    inner_env = step_env_map(inner)

    caller_env =
      caller
      |> step_env_map()
      |> Map.reject(fn {k, _v} -> String.starts_with?(k, "WALLY_INPUT_") end)

    plugin_inputs =
      inner_env
      |> Enum.filter(fn {k, _v} -> WallyWest.Contract.plugin_input_env_key?(k) end)
      |> Map.new()

    merged =
      inner_env
      |> Map.merge(caller_env)
      |> Map.merge(plugin_inputs)

    if map_size(merged) > 0 do
      Map.put(inner, :env, merged)
    else
      inner
    end
  end

  defp inherit_image_network_services(inner, caller) do
    caller_img = non_blank_str(Map.get(caller, :image) || Map.get(caller, "image"))
    inner_img = non_blank_str(Map.get(inner, :image) || Map.get(inner, "image"))
    effective_img = caller_img || inner_img

    step = Map.put(inner, :image, effective_img)

    caller_net = non_blank_str(Map.get(caller, :network) || Map.get(caller, "network"))
    inner_net = non_blank_str(Map.get(inner, :network) || Map.get(inner, "network"))
    effective_net = caller_net || inner_net

    step =
      if is_binary(effective_img) and effective_net == "egress" do
        Map.put(step, :network, "egress")
      else
        Map.drop(step, [:network, "network"])
      end

    caller_svcs = Map.get(caller, :services) || Map.get(caller, "services")
    inner_svcs = Map.get(inner, :services) || Map.get(inner, "services")

    effective_svcs =
      cond do
        is_list(caller_svcs) and caller_svcs != [] -> caller_svcs
        is_list(inner_svcs) and inner_svcs != [] -> inner_svcs
        true -> nil
      end

    if is_binary(effective_img) and is_list(effective_svcs) and effective_svcs != [] do
      Map.put(step, :services, effective_svcs)
    else
      Map.drop(step, [:services, "services"])
    end
  end

  defp inherit_source(inner, caller) do
    caller_src = Map.get(caller, :source) || Map.get(caller, "source")
    inner_src = Map.get(inner, :source) || Map.get(inner, "source")

    cond do
      is_map(caller_src) -> Map.put(inner, :source, caller_src)
      is_map(inner_src) -> Map.put(inner, :source, inner_src)
      true -> Map.put(inner, :source, nil)
    end
  end

  defp inherit_runs_on(inner, caller) do
    caller_tags = list_field(caller, :runs_on, "runs_on")
    inner_tags = list_field(inner, :runs_on, "runs_on")
    effective = if caller_tags != [], do: caller_tags, else: inner_tags
    Map.put(inner, :runs_on, effective)
  end

  defp inherit_paths(inner, caller) do
    caller_paths = list_field(caller, :paths, "paths")
    inner_paths = list_field(inner, :paths, "paths")
    Map.put(inner, :paths, Enum.uniq(inner_paths ++ caller_paths))
  end

  defp inherit_if(inner, caller, true) do
    caller_if = non_blank_str(Map.get(caller, :if) || Map.get(caller, "if")) || "success"
    inner_if = non_blank_str(Map.get(inner, :if) || Map.get(inner, "if")) || "success"
    effective = if caller_if != "success", do: caller_if, else: inner_if
    Map.put(inner, :if, effective)
  end

  defp inherit_if(inner, _caller, false), do: inner

  defp inherit_continue_on_error(inner, caller) do
    caller_coe = Map.get(caller, :continue_on_error, Map.get(caller, "continue_on_error", false))
    inner_coe = Map.get(inner, :continue_on_error, Map.get(inner, "continue_on_error", false))
    Map.put(inner, :continue_on_error, caller_coe == true or inner_coe == true)
  end

  defp inherit_timeout(inner, caller) do
    caller_t = Map.get(caller, :timeout_seconds) || Map.get(caller, "timeout_seconds")
    inner_t = Map.get(inner, :timeout_seconds) || Map.get(inner, "timeout_seconds") || 60

    effective =
      cond do
        is_integer(caller_t) and caller_t != 60 -> caller_t
        is_integer(inner_t) -> inner_t
        is_integer(caller_t) -> caller_t
        true -> 60
      end

    Map.put(inner, :timeout_seconds, effective)
  end

  defp inherit_optional_field(inner, caller, atom_key, str_key) do
    caller_val = Map.get(caller, atom_key) || Map.get(caller, str_key)
    inner_val = Map.get(inner, atom_key) || Map.get(inner, str_key)

    cond do
      not is_nil(caller_val) -> Map.put(inner, atom_key, caller_val)
      not is_nil(inner_val) -> Map.put(inner, atom_key, inner_val)
      true -> inner
    end
  end

  defp step_env_map(step) when is_map(step) do
    case Map.get(step, :env) || Map.get(step, "env") do
      m when is_map(m) and not is_struct(m) ->
        Map.new(m, fn {k, v} -> {to_string(k), v} end)

      _ ->
        %{}
    end
  end

  defp list_field(step, atom_key, str_key) when is_map(step) do
    case Map.get(step, atom_key) || Map.get(step, str_key) do
      list when is_list(list) -> list
      _ -> []
    end
  end

  defp non_blank_str(v) when is_binary(v) do
    t = String.trim(v)
    if t == "", do: nil, else: t
  end

  defp non_blank_str(_), do: nil

  defp prefixed_key(prefix, key) do
    candidate = prefix <> "_" <> key

    if String.length(candidate) <= 64 and key_ok?(candidate) do
      candidate
    else
      hash =
        :crypto.hash(:sha256, candidate)
        |> Base.encode16(case: :lower)
        |> binary_part(0, 8)

      trimmed = String.slice(prefix, 0, 40)
      trimmed <> "_" <> hash
    end
  end

  defp key_ok?(key) when is_binary(key), do: Regex.match?(~r/^[a-z0-9][a-z0-9_-]{0,63}$/, key)
  defp key_ok?(_), do: false

  defp remap_needs(step, keymap) do
    needs =
      step_needs(step)
      |> Enum.flat_map(fn need -> Map.get(keymap, need, [need]) end)
      |> Enum.uniq()

    Map.put(step, :needs, needs)
  end

  defp terminal_keys(steps) do
    keys = MapSet.new(steps, & &1.key)

    depended =
      steps
      |> Enum.flat_map(&step_needs/1)
      |> Enum.filter(&MapSet.member?(keys, &1))
      |> MapSet.new()

    steps
    |> Enum.map(& &1.key)
    |> Enum.reject(&MapSet.member?(depended, &1))
  end

  defp drop_uses_fields(steps) do
    Enum.map(steps, fn step ->
      Map.drop(step, [:uses, :with, "uses", "with"])
    end)
  end

  defp step_uses?(step), do: is_binary(step_uses(step))

  defp cross_repo_step?(step) do
    case step_uses(step) do
      uses when is_binary(uses) -> WallyWest.ReusableWorkflow.cross_repo_ref?(uses)
      _ -> false
    end
  end

  defp step_has_strategy?(step) when is_map(step) do
    not is_nil(Map.get(step, :strategy, Map.get(step, "strategy")))
  end

  defp step_has_strategy?(_), do: false

  defp step_uses(step) when is_map(step) do
    case Map.get(step, :uses) || Map.get(step, "uses") do
      uses when is_binary(uses) and uses != "" -> uses
      _ -> nil
    end
  end

  defp step_uses(_), do: nil

  defp step_with(step) when is_map(step) do
    case Map.get(step, :with) || Map.get(step, "with") do
      with_map when is_map(with_map) and not is_struct(with_map) ->
        Map.new(with_map, fn {k, v} -> {to_string(k), v} end)

      _ ->
        %{}
    end
  end

  defp step_key(step), do: Map.get(step, :key) || Map.get(step, "key")
  defp step_name(step), do: Map.get(step, :name) || Map.get(step, "name")

  defp step_needs(step) do
    case Map.get(step, :needs) || Map.get(step, "needs") do
      needs when is_list(needs) -> needs
      _ -> []
    end
  end

  defp item_kind(item) when is_map(item) do
    case Map.get(item, :kind) || Map.get(item, "kind") do
      "plugin" -> "plugin"
      _ -> "template"
    end
  end

  defp persistable_template(parsed) do
    %{
      kind: "template",
      name: parsed.name,
      version: parsed.version,
      steps: parsed.steps
    }
  end

  defp persistable_plugin(parsed) do
    %{
      kind: "plugin",
      source: "custom",
      name: parsed.name,
      version: parsed.version,
      title: parsed.title,
      description: parsed.description,
      category: parsed.category,
      tags: parsed.tags,
      inputs: parsed.inputs,
      steps: parsed.steps
    }
  end

  defp public_template(item) do
    %{
      name: item.name,
      version: item.version,
      steps: item.steps
    }
  end

  defp template_hash(item) do
    WallyWest.Contract.canonical_hash(%{
      "name" => item.name,
      "steps" => item.steps,
      "version" => item.version
    })
  end

  defp plugin_hash(item) do
    WallyWest.Contract.canonical_hash(%{
      "category" => item.category,
      "description" => item.description,
      "inputs" => Enum.map(item.inputs, &WallyWest.Plugins.public_input_spec/1),
      "kind" => "plugin",
      "name" => item.name,
      "steps" => item.steps,
      "tags" => item.tags,
      "title" => item.title,
      "version" => item.version
    })
  end

  defp load_items do
    file = path()

    case File.read(file) do
      {:ok, body} ->
        case Jason.decode(body) do
          {:ok, %{"items" => items}} when is_list(items) ->
            Enum.flat_map(items, &decode_item/1)

          {:ok, items} when is_list(items) ->
            Enum.flat_map(items, &decode_item/1)

          _ ->
            []
        end

      {:error, :enoent} ->
        []

      {:error, _} ->
        []
    end
  end

  defp decode_item(%{"kind" => "plugin"} = raw) do
    case WallyWest.Plugins.parse_custom_plugin(raw) do
      {:ok, parsed} -> [persistable_plugin(parsed)]
      {:error, _} -> []
    end
  end

  defp decode_item(raw) when is_map(raw) do
    case WallyWest.Contract.parse_template(raw) do
      {:ok, parsed} -> [persistable_template(parsed)]
      {:error, _} -> []
    end
  end

  defp decode_item(_), do: []

  defp write_items(items) do
    file = path()
    dir = Path.dirname(file)
    :ok = File.mkdir_p(dir)

    payload = %{
      "schema_version" => 1,
      "items" => Enum.map(items, &encode_persisted_item/1)
    }

    tmp = file <> ".tmp"
    :ok = File.write(tmp, Jason.encode!(payload))
    :ok = File.rename(tmp, file)
    :ok
  end

  defp encode_persisted_item(%{kind: "plugin"} = item) do
    %{
      "kind" => "plugin",
      "source" => "custom",
      "name" => item.name,
      "version" => item.version,
      "title" => item.title,
      "description" => item.description,
      "category" => item.category,
      "tags" => item.tags,
      "inputs" => Enum.map(item.inputs, &WallyWest.Plugins.public_input_spec/1),
      "steps" => Enum.map(item.steps, &stringify_step/1)
    }
  end

  defp encode_persisted_item(item) do
    %{
      "kind" => "template",
      "name" => item.name,
      "version" => item.version,
      "steps" => Enum.map(item.steps, &stringify_step/1)
    }
  end

  defp stringify_step(step) when is_map(step) do
    WallyWest.Contract.to_json(step)
  end

  defp ensure_table do
    case :ets.whereis(@table) do
      :undefined ->
        :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])

      _tid ->
        @table
    end
  rescue
    ArgumentError -> @table
  end

  defp load_table(items) do
    ensure_table()
    :ets.delete_all_objects(@table)

    Enum.each(items, fn item ->
      :ets.insert(@table, {{item.name, item.version}, item})
    end)

    :ok
  end
end
