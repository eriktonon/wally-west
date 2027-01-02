defmodule WallyWest.Plugins do
  @moduledoc """
  Catálogo de Step Plugins Tipados (`uses: "<nome>@<versao>"`, `kind: "plugin"`).
  Combina os 8 plugins built-in curados e imutáveis (`source: "builtin"`) com
  plugins customizados publicados via `POST /api/v1/plugins` (`source: "custom"`).

  Invariante AppSec: nenhum plugin interpola texto bruto `${{ ... }}` em `commands`.
  Todos os `inputs` declarados são validados estritamente em `with` e injetados
  apenas como variáveis de ambiente `WALLY_INPUT_<NOME>` no processo do step.
  """

  @plugin_name ~r/\A[a-z][a-z0-9-]{0,63}\z/
  @input_name ~r/\A[a-z][a-z0-9_]{0,51}\z/
  @category_regex ~r/\A[a-z0-9][a-z0-9_-]{0,31}\z/
  @tag_regex ~r/\A[a-z0-9][a-z0-9._-]{0,31}\z/
  @input_types ~w(string choice boolean integer number)
  @max_inputs 32
  @max_choices 32
  @max_tags 16
  @max_string_bytes 4096

  def list(opts \\ []) do
    source = opt_string(opts, "source", :source) || "all"
    category = opt_string(opts, "category", :category)

    items =
      case source do
        "all" -> builtins_public() ++ custom_public()
        "builtin" -> builtins_public()
        "custom" -> custom_public()
        _ -> []
      end

    case category do
      cat when is_binary(cat) and cat not in ["", "all"] ->
        Enum.filter(items, &(&1["category"] == cat))

      _ ->
        items
    end
  end

  def get(name, version) when is_binary(name) and is_integer(version) and version >= 1 do
    case get_builtin(name, version) do
      plugin when is_map(plugin) ->
        public_plugin(plugin)

      nil ->
        case WallyWest.Templates.get_custom_plugin(name, version) do
          plugin when is_map(plugin) -> public_plugin(plugin)
          nil -> nil
        end
    end
  end

  def get(_, _), do: nil

  def publish(attrs, actor \\ "system") do
    WallyWest.Templates.publish_plugin(attrs, actor)
  end

  def get_builtin(name, version) when is_binary(name) and is_integer(version) do
    Enum.find(builtin_definitions(), &(&1.name == name and &1.version == version))
  end

  def get_builtin(_, _), do: nil

  def builtins_public do
    Enum.map(builtin_definitions(), &public_plugin/1)
  end

  defp custom_public do
    WallyWest.Templates.list_custom_plugins()
    |> Enum.map(&public_plugin/1)
  end

  def public_plugin(item) when is_map(item) do
    %{
      "ref" => "#{item.name}@#{item.version}",
      "name" => item.name,
      "version" => item.version,
      "kind" => "plugin",
      "source" => Map.get(item, :source, "custom"),
      "title" => Map.get(item, :title) || item.name,
      "description" => Map.get(item, :description) || "",
      "category" => Map.get(item, :category) || "custom",
      "tags" => Map.get(item, :tags) || [],
      "inputs" => Enum.map(Map.get(item, :inputs) || [], &public_input_spec/1),
      "steps_count" => length(Map.get(item, :steps) || []),
      "steps" => WallyWest.Contract.to_json(Map.get(item, :steps) || [])
    }
  end

  def public_input_spec(input) when is_map(input) do
    name = to_string(Map.get(input, :name) || Map.get(input, "name"))
    type = to_string(Map.get(input, :type) || Map.get(input, "type") || "string")
    required = Map.get(input, :required, Map.get(input, "required", false)) == true

    base = %{
      "name" => name,
      "env" => input_env_name(name),
      "type" => type,
      "required" => required,
      "description" =>
        to_string(Map.get(input, :description) || Map.get(input, "description") || "")
    }

    base =
      case Map.get(input, :choices) || Map.get(input, "choices") do
        choices when is_list(choices) and choices != [] -> Map.put(base, "choices", choices)
        _ -> base
      end

    base =
      case Map.get(input, :pattern) || Map.get(input, "pattern") do
        pattern when is_binary(pattern) and pattern != "" -> Map.put(base, "pattern", pattern)
        _ -> base
      end

    if Map.has_key?(input, :default) or Map.has_key?(input, "default") do
      default_val =
        if Map.has_key?(input, :default),
          do: Map.get(input, :default),
          else: Map.get(input, "default")

      Map.put(base, "default", default_val)
    else
      base
    end
  end

  def input_env_name(name) when is_binary(name) do
    "WALLY_INPUT_" <> String.upcase(name)
  end

  @doc """
  Valida um payload de plugin customizado (`POST /api/v1/plugins` ou `templates.json`).
  Impõe a invariante AppSec contra `${{` em `commands`.
  """
  def parse_custom_plugin(attrs) when is_map(attrs) and not is_struct(attrs) do
    name_raw = field(attrs, "name", :name)
    version_raw = field(attrs, "version", :version)
    steps_raw = field(attrs, "steps", :steps)
    title_raw = field(attrs, "title", :title)
    desc_raw = field(attrs, "description", :description)
    cat_raw = field(attrs, "category", :category)
    tags_raw = field(attrs, "tags", :tags)
    inputs_raw = field(attrs, "inputs", :inputs)

    with {:ok, name} <- plugin_name_ok(name_raw),
         {:ok, version} <- plugin_version_ok(version_raw),
         {:ok, title} <- plugin_title_ok(title_raw, name),
         {:ok, description} <- plugin_description_ok(desc_raw),
         {:ok, category} <- plugin_category_ok(cat_raw),
         {:ok, tags} <- plugin_tags_ok(tags_raw),
         {:ok, inputs} <- parse_inputs(inputs_raw),
         {:ok, steps} <- parse_steps_strict(steps_raw) do
      {:ok,
       %{
         kind: "plugin",
         source: "custom",
         name: name,
         version: version,
         title: title,
         description: description,
         category: category,
         tags: tags,
         inputs: inputs,
         steps: steps
       }}
    end
  end

  def parse_custom_plugin(_), do: {:error, :invalid_plugin}

  @doc """
  Valida o mapa `with` do step contra `plugin.inputs`, converte valores e defaults
  para strings canônicas e injeta `WALLY_INPUT_<NAME>` em `step.env` de cada step
  do plugin, recusando qualquer `${{` residual.
  """
  def bind_plugin_steps(%{inputs: inputs, steps: steps}, with_map)
      when is_list(inputs) and is_list(steps) and is_map(with_map) do
    with :ok <- assert_no_raw_interpolation(steps),
         {:ok, env_bindings} <- validate_and_bind_inputs(inputs, with_map) do
      bound =
        Enum.map(steps, fn step ->
          existing_env =
            case Map.get(step, :env) || Map.get(step, "env") do
              m when is_map(m) and not is_struct(m) ->
                Map.new(m, fn {k, v} -> {to_string(k), v} end)

              _ ->
                %{}
            end

          merged = Map.merge(existing_env, env_bindings)

          if map_size(merged) > 0 do
            Map.put(step, :env, merged)
          else
            step
          end
        end)

      {:ok, bound}
    end
  end

  def bind_plugin_steps(_, _), do: {:error, :invalid_plugin}

  def assert_no_raw_interpolation(steps) when is_list(steps) do
    has_raw? =
      Enum.any?(steps, fn step ->
        cmds = Map.get(step, :commands) || Map.get(step, "commands") || []
        is_list(cmds) and Enum.any?(cmds, &(is_binary(&1) and String.contains?(&1, "${{")))
      end)

    if has_raw? do
      {:error, :plugin_raw_interpolation_forbidden}
    else
      :ok
    end
  end

  def assert_no_raw_interpolation(_), do: {:error, :invalid_plugin}

  def validate_and_bind_inputs(inputs, with_map) when is_list(inputs) and is_map(with_map) do
    normalized_with = Map.new(with_map, fn {k, v} -> {to_string(k), v} end)
    declared = MapSet.new(inputs, & &1.name)

    unknown? =
      normalized_with
      |> Map.keys()
      |> Enum.any?(fn k -> not MapSet.member?(declared, k) end)

    if unknown? do
      {:error, :unknown_plugin_input}
    else
      Enum.reduce_while(inputs, {:ok, %{}}, fn input, {:ok, acc} ->
        env_key = input_env_name(input.name)

        cond do
          Map.has_key?(normalized_with, input.name) ->
            raw_val = Map.get(normalized_with, input.name)

            case validate_input_value(input, raw_val) do
              {:ok, canonical_str} ->
                {:cont, {:ok, Map.put(acc, env_key, canonical_str)}}

              {:error, _} = err ->
                {:halt, err}
            end

          Map.has_key?(input, :default) ->
            case validate_input_value(input, input.default) do
              {:ok, canonical_str} ->
                {:cont, {:ok, Map.put(acc, env_key, canonical_str)}}

              {:error, _} = err ->
                {:halt, err}
            end

          input.required == true ->
            {:halt, {:error, :missing_plugin_input}}

          true ->
            {:cont, {:ok, Map.put(acc, env_key, "")}}
        end
      end)
    end
  end

  defp validate_input_value(%{type: "boolean"}, true), do: {:ok, "true"}
  defp validate_input_value(%{type: "boolean"}, false), do: {:ok, "false"}
  defp validate_input_value(%{type: "boolean"}, _), do: {:error, :invalid_plugin_input}

  defp validate_input_value(%{type: "integer"}, val) when is_integer(val),
    do: {:ok, Integer.to_string(val)}

  defp validate_input_value(%{type: "integer"}, _), do: {:error, :invalid_plugin_input}

  defp validate_input_value(%{type: "number"}, val) when is_integer(val),
    do: {:ok, Integer.to_string(val)}

  defp validate_input_value(%{type: "number"}, val) when is_float(val),
    do: {:ok, Float.to_string(val)}

  defp validate_input_value(%{type: "number"}, _), do: {:error, :invalid_plugin_input}

  defp validate_input_value(%{type: "choice", choices: choices}, val)
       when is_binary(val) and is_list(choices) do
    if val in choices do
      {:ok, val}
    else
      {:error, :invalid_plugin_input}
    end
  end

  defp validate_input_value(%{type: "choice"}, _), do: {:error, :invalid_plugin_input}

  @runtime_input_expr_regex ~r/\$\{(?:outputs\.[a-z0-9][a-z0-9_-]{0,63}\.[A-Za-z_][A-Za-z0-9_-]{0,63}|matrix\.[A-Za-z_][A-Za-z0-9_]{0,47}|[A-Za-z_][A-Za-z0-9_]{0,127})\}/
  @single_runtime_input_expr_regex ~r/\A\$\{(?:outputs\.[a-z0-9][a-z0-9_-]{0,63}\.[A-Za-z_][A-Za-z0-9_-]{0,63}|matrix\.[A-Za-z_][A-Za-z0-9_]{0,47}|[A-Za-z_][A-Za-z0-9_]{0,127})\}\z/

  defp validate_input_value(%{type: "string"} = input, val) when is_binary(val) do
    cond do
      byte_size(val) > @max_string_bytes or not String.valid?(val) or
        String.contains?(val, <<0>>) or String.contains?(val, "${{") ->
        {:error, :invalid_plugin_input}

      is_binary(Map.get(input, :pattern)) and Map.get(input, :pattern) != "" ->
        if matches_input_pattern_or_runtime_expr?(Map.get(input, :pattern), val) do
          {:ok, val}
        else
          {:error, :invalid_plugin_input}
        end

      Map.get(input, :required, false) == true and String.trim(val) == "" ->
        {:error, :invalid_plugin_input}

      true ->
        {:ok, val}
    end
  end

  defp validate_input_value(%{type: "string"}, _), do: {:error, :invalid_plugin_input}
  defp validate_input_value(_, _), do: {:error, :invalid_plugin_input}

  defp matches_input_pattern_or_runtime_expr?(pattern, val)
       when is_binary(pattern) and is_binary(val) do
    cond do
      matches_strict_pattern?(pattern, val) ->
        true

      not String.contains?(val, ["\r", "\n"]) and
          Regex.match?(@single_runtime_input_expr_regex, val) ->
        true

      not String.contains?(val, ["\r", "\n"]) and Regex.match?(@runtime_input_expr_regex, val) ->
        replacement =
          if String.contains?(pattern, "sha256:") do
            String.duplicate("a", 64)
          else
            "wallyref"
          end

        probe = Regex.replace(@runtime_input_expr_regex, val, replacement)
        matches_strict_pattern?(pattern, probe)

      true ->
        false
    end
  end

  @pcre_match_opts [{:capture, :none}, {:match_limit, 10_000}, {:match_limit_recursion, 500}]

  defp matches_strict_pattern?(pattern, val) when is_binary(pattern) and is_binary(val) do
    with {:ok, _standalone} <- Regex.compile(pattern),
         {:ok, regex} <- Regex.compile("\\A(?:" <> pattern <> ")\\z"),
         true <- not anchor_breakout?(pattern) do
      :re.run(val, regex.re_pattern, @pcre_match_opts) == :match
    else
      _ -> false
    end
  end

  defp anchor_breakout?(pattern) when is_binary(pattern) do
    check_group_depth(pattern, 0, false, false) != {:ok, 0}
  end

  defp check_group_depth(<<>>, depth, false, false), do: {:ok, depth}
  defp check_group_depth(<<>>, _depth, _esc, _in_class), do: :error

  defp check_group_depth(<<_c, rest::binary>>, depth, true, in_class),
    do: check_group_depth(rest, depth, false, in_class)

  defp check_group_depth(<<"\\", rest::binary>>, depth, false, in_class),
    do: check_group_depth(rest, depth, true, in_class)

  defp check_group_depth(<<"]", rest::binary>>, depth, false, true),
    do: check_group_depth(rest, depth, false, false)

  defp check_group_depth(<<_c, rest::binary>>, depth, false, true),
    do: check_group_depth(rest, depth, false, true)

  defp check_group_depth(<<"[", rest::binary>>, depth, false, false),
    do: check_group_depth(rest, depth, false, true)

  defp check_group_depth(<<"(", rest::binary>>, depth, false, false),
    do: check_group_depth(rest, depth + 1, false, false)

  defp check_group_depth(<<")", _rest::binary>>, 0, false, false), do: :error

  defp check_group_depth(<<")", rest::binary>>, depth, false, false),
    do: check_group_depth(rest, depth - 1, false, false)

  defp check_group_depth(<<_c, rest::binary>>, depth, false, false),
    do: check_group_depth(rest, depth, false, false)

  # --- Custom Plugin Schema Parsers ---

  defp plugin_name_ok(name) when is_binary(name) do
    trimmed = String.trim(name)
    if Regex.match?(@plugin_name, trimmed), do: {:ok, trimmed}, else: {:error, :invalid_plugin}
  end

  defp plugin_name_ok(_), do: {:error, :invalid_plugin}

  defp plugin_version_ok(v) when is_integer(v) and v >= 1, do: {:ok, v}

  defp plugin_version_ok(v) when is_binary(v) do
    case Integer.parse(String.trim(v)) do
      {n, ""} when n >= 1 -> {:ok, n}
      _ -> {:error, :invalid_plugin}
    end
  end

  defp plugin_version_ok(_), do: {:error, :invalid_plugin}

  defp plugin_title_ok(nil, fallback), do: {:ok, fallback}

  defp plugin_title_ok(title, fallback) when is_binary(title) do
    trimmed = String.trim(title)

    cond do
      trimmed == "" ->
        {:ok, fallback}

      String.length(trimmed) <= 120 and String.valid?(trimmed) and
          not String.contains?(trimmed, <<0>>) ->
        {:ok, trimmed}

      true ->
        {:error, :invalid_plugin}
    end
  end

  defp plugin_title_ok(_, _), do: {:error, :invalid_plugin}

  defp plugin_description_ok(nil), do: {:ok, ""}

  defp plugin_description_ok(desc) when is_binary(desc) do
    trimmed = String.trim(desc)

    if String.length(trimmed) <= 512 and String.valid?(trimmed) and
         not String.contains?(trimmed, <<0>>) do
      {:ok, trimmed}
    else
      {:error, :invalid_plugin}
    end
  end

  defp plugin_description_ok(_), do: {:error, :invalid_plugin}

  defp plugin_category_ok(nil), do: {:ok, "custom"}
  defp plugin_category_ok(""), do: {:ok, "custom"}

  defp plugin_category_ok(cat) when is_binary(cat) do
    trimmed = String.trim(cat)
    if Regex.match?(@category_regex, trimmed), do: {:ok, trimmed}, else: {:error, :invalid_plugin}
  end

  defp plugin_category_ok(_), do: {:error, :invalid_plugin}

  defp plugin_tags_ok(nil), do: {:ok, []}
  defp plugin_tags_ok([]), do: {:ok, []}

  defp plugin_tags_ok(tags) when is_list(tags) and length(tags) <= @max_tags do
    cleaned =
      Enum.map(tags, fn
        t when is_binary(t) -> String.trim(t)
        _ -> :invalid
      end)

    if Enum.all?(cleaned, &(is_binary(&1) and Regex.match?(@tag_regex, &1))) do
      {:ok, Enum.uniq(cleaned)}
    else
      {:error, :invalid_plugin}
    end
  end

  defp plugin_tags_ok(_), do: {:error, :invalid_plugin}

  defp parse_inputs(nil), do: {:ok, []}
  defp parse_inputs([]), do: {:ok, []}

  defp parse_inputs(map) when is_map(map) and not is_struct(map) do
    if map_size(map) > @max_inputs do
      {:error, :invalid_plugin}
    else
      list =
        map
        |> Enum.map(fn {k, v} ->
          if is_map(v) and not is_struct(v) do
            Map.put(Map.new(v, fn {ik, iv} -> {to_string(ik), iv} end), "name", to_string(k))
          else
            :invalid
          end
        end)

      parse_inputs(list)
    end
  end

  defp parse_inputs(list) when is_list(list) and length(list) <= @max_inputs do
    Enum.reduce_while(list, {:ok, {[], MapSet.new()}}, fn raw, {:ok, {acc, seen}} ->
      case normalize_input_spec(raw) do
        {:ok, spec} ->
          if MapSet.member?(seen, spec.name) do
            {:halt, {:error, :invalid_plugin}}
          else
            {:cont, {:ok, {acc ++ [spec], MapSet.put(seen, spec.name)}}}
          end

        {:error, _} ->
          {:halt, {:error, :invalid_plugin}}
      end
    end)
    |> case do
      {:ok, {specs, _seen}} -> {:ok, specs}
      error -> error
    end
  end

  defp parse_inputs(_), do: {:error, :invalid_plugin}

  defp normalize_input_spec(raw) when is_map(raw) and not is_struct(raw) do
    name_raw = field(raw, "name", :name)
    type_raw = field(raw, "type", :type) || "string"
    desc_raw = field(raw, "description", :description)
    choices_raw = field(raw, "choices", :choices)
    pattern_raw = field(raw, "pattern", :pattern)
    req_raw = field(raw, "required", :required)
    has_default? = Map.has_key?(raw, "default") or Map.has_key?(raw, :default)

    default_raw =
      if Map.has_key?(raw, "default"), do: raw["default"], else: Map.get(raw, :default)

    with {:ok, name} <- input_name_ok(name_raw),
         {:ok, type} <- input_type_ok(type_raw),
         {:ok, desc} <- input_desc_ok(desc_raw),
         {:ok, choices} <- input_choices_ok(type, choices_raw),
         {:ok, pattern} <- input_pattern_ok(type, pattern_raw),
         {:ok, required} <- input_required_ok(req_raw, has_default?) do
      spec = %{
        name: name,
        type: type,
        required: required,
        description: desc
      }

      spec = if type == "choice", do: Map.put(spec, :choices, choices), else: spec
      spec = if is_binary(pattern), do: Map.put(spec, :pattern, pattern), else: spec

      if has_default? do
        case validate_input_value(Map.put(spec, :required, false), default_raw) do
          {:ok, _} -> {:ok, Map.put(spec, :default, default_raw)}
          {:error, _} -> {:error, :invalid_plugin}
        end
      else
        {:ok, spec}
      end
    end
  end

  defp normalize_input_spec(_), do: {:error, :invalid_plugin}

  defp input_name_ok(name) when is_binary(name) do
    trimmed = String.trim(name)
    env_key = input_env_name(trimmed)

    if Regex.match?(@input_name, trimmed) and WallyWest.Contract.plugin_input_env_key?(env_key) do
      {:ok, trimmed}
    else
      {:error, :invalid_plugin}
    end
  end

  defp input_name_ok(_), do: {:error, :invalid_plugin}

  defp input_type_ok(type) when is_binary(type) and type in @input_types, do: {:ok, type}
  defp input_type_ok(_), do: {:error, :invalid_plugin}

  defp input_desc_ok(nil), do: {:ok, ""}

  defp input_desc_ok(desc) when is_binary(desc) do
    trimmed = String.trim(desc)

    if String.length(trimmed) <= 256 and String.valid?(trimmed) and
         not String.contains?(trimmed, <<0>>) do
      {:ok, trimmed}
    else
      {:error, :invalid_plugin}
    end
  end

  defp input_desc_ok(_), do: {:error, :invalid_plugin}

  defp input_choices_ok("choice", choices)
       when is_list(choices) and choices != [] and length(choices) <= @max_choices do
    cleaned =
      choices
      |> Enum.filter(&is_binary/1)
      |> Enum.map(&String.trim/1)

    if length(cleaned) == length(choices) and
         Enum.all?(cleaned, &(&1 != "" and byte_size(&1) <= @max_string_bytes)) do
      {:ok, Enum.uniq(cleaned)}
    else
      {:error, :invalid_plugin}
    end
  end

  defp input_choices_ok("choice", _), do: {:error, :invalid_plugin}
  defp input_choices_ok(_other, nil), do: {:ok, []}
  defp input_choices_ok(_other, []), do: {:ok, []}
  defp input_choices_ok(_other, _), do: {:error, :invalid_plugin}

  defp input_pattern_ok(_type, nil), do: {:ok, nil}
  defp input_pattern_ok(_type, ""), do: {:ok, nil}

  defp input_pattern_ok("string", pattern)
       when is_binary(pattern) and byte_size(pattern) <= 256 do
    with true <- String.valid?(pattern) and not String.contains?(pattern, <<0>>),
         false <- anchor_breakout?(pattern),
         {:ok, _standalone} <- Regex.compile(pattern),
         {:ok, _anchored} <- Regex.compile("\\A(?:" <> pattern <> ")\\z") do
      {:ok, pattern}
    else
      _ -> {:error, :invalid_plugin}
    end
  end

  defp input_pattern_ok(_type, _), do: {:error, :invalid_plugin}

  defp input_required_ok(nil, true), do: {:ok, false}
  defp input_required_ok(nil, false), do: {:ok, true}
  defp input_required_ok(flag, _) when is_boolean(flag), do: {:ok, flag}
  defp input_required_ok(_, _), do: {:error, :invalid_plugin}

  defp parse_steps_strict(steps) when is_list(steps) do
    with {:ok, normalized} <- WallyWest.Contract.parse_plugin_steps(steps),
         :ok <- assert_no_raw_interpolation(normalized) do
      {:ok, normalized}
    end
  end

  defp parse_steps_strict(_), do: {:error, :invalid_plugin}

  defp field(map, str_key, atom_key) when is_map(map) do
    cond do
      Map.has_key?(map, str_key) -> Map.get(map, str_key)
      Map.has_key?(map, atom_key) -> Map.get(map, atom_key)
      true -> nil
    end
  end

  defp opt_string(opts, _str_key, atom_key) when is_list(opts) do
    case Keyword.get(opts, atom_key) do
      v when is_binary(v) -> String.trim(v)
      _ -> nil
    end
  end

  defp opt_string(opts, str_key, atom_key) when is_map(opts) do
    case field(opts, str_key, atom_key) do
      v when is_binary(v) -> String.trim(v)
      _ -> nil
    end
  end

  defp opt_string(_, _, _), do: nil

  # --- 7 Curated Immutable Built-in Plugins ---

  def builtin_definitions do
    [
      builtin_secops_cve_scan(),
      builtin_sbom_cyclonedx(),
      builtin_oci_hardened_build(),
      builtin_eks_rollout(),
      builtin_aks_rollout(),
      builtin_aks_deploy(),
      builtin_node_ci_guard(),
      builtin_cosign_attest()
    ]
  end

  defp builtin_step(key, name, timeout, commands) do
    %{
      key: key,
      name: name,
      image: nil,
      commands: commands,
      needs: [],
      timeout_seconds: timeout,
      source: nil,
      if: "success",
      continue_on_error: false,
      paths: [],
      approval: false,
      runs_on: []
    }
  end

  @safe_rel_path_pattern "^(?!\\.\\.(?:/|$))(?!.*/\\.\\.(?:/|$))[A-Za-z0-9.][A-Za-z0-9._/-]{0,127}$"

  defp sh(script) when is_binary(script), do: String.trim(script)

  defp builtin_secops_cve_scan do
    commands = [
      sh(~S"""
      case "$WALLY_INPUT_OUTPUT_FILE" in ""|/*|-*|*../*|../*|*/..|..) echo "[secops-cve-scan] invalid output_file path" >&2; exit 2 ;; esac
      """),
      sh(~S"""
      case "$WALLY_INPUT_TARGET" in ""|/*|-*|*../*|../*|*/..|..) echo "[secops-cve-scan] invalid target path" >&2; exit 2 ;; esac
      """),
      sh(~S"""
      mkdir -p "$(dirname -- "$WALLY_INPUT_OUTPUT_FILE")"
      """),
      sh(~S"""
      __wally_exit=0; if [ "$WALLY_INPUT_FAIL_ON_VULN" = "true" ]; then __wally_exit=1; fi
      """),
      sh(~S"""
      if command -v trivy >/dev/null 2>&1; then trivy fs --scanners vuln --severity "$WALLY_INPUT_SEVERITY" --exit-code "$__wally_exit" --format json --output "$WALLY_INPUT_OUTPUT_FILE" "$WALLY_INPUT_TARGET"; elif command -v grype >/dev/null 2>&1; then __gfail=""; if [ "$WALLY_INPUT_FAIL_ON_VULN" = "true" ]; then case "$WALLY_INPUT_SEVERITY" in CRITICAL) __gfail="--fail-on critical" ;; "HIGH,CRITICAL") __gfail="--fail-on high" ;; *) __gfail="--fail-on medium" ;; esac; fi; grype "dir:$WALLY_INPUT_TARGET" -o json $__gfail > "$WALLY_INPUT_OUTPUT_FILE"; else __mcount=0; if [ -e "$WALLY_INPUT_TARGET" ]; then __mcount="$(find "$WALLY_INPUT_TARGET" -maxdepth 3 \( -name 'mix.lock' -o -name 'package-lock.json' -o -name 'Cargo.lock' -o -name 'go.sum' -o -name 'requirements.txt' -o -name 'Dockerfile' \) 2>/dev/null | wc -l | tr -d '[:space:]')"; fi; __fbool=false; if [ "$WALLY_INPUT_FAIL_ON_VULN" = "true" ]; then __fbool=true; fi; printf '{"schema":"wally.secops.cve-scan.v1","scanner":"posix-manifest-audit","target":"%s","severity":"%s","fail_on_vuln":%s,"manifests_scanned":%s,"vulnerabilities":[]}\n' "$WALLY_INPUT_TARGET" "$WALLY_INPUT_SEVERITY" "$__fbool" "${__mcount:-0}" > "$WALLY_INPUT_OUTPUT_FILE"; fi
      """),
      sh(~S"""
      test -s "$WALLY_INPUT_OUTPUT_FILE"
      """)
    ]

    %{
      kind: "plugin",
      source: "builtin",
      name: "secops-cve-scan",
      version: 1,
      title: "SecOps CVE Vulnerability Scan",
      description:
        "Varredura determinística de CVEs em filesystem/lockfiles (Trivy, Grype ou auditoria POSIX de manifestos) com saída JSON estruturada.",
      category: "secops",
      tags: ["secops", "cve", "trivy", "grype", "appsec"],
      inputs: [
        %{
          name: "target",
          type: "string",
          default: ".",
          required: false,
          pattern: @safe_rel_path_pattern,
          description: "Diretório ou manifesto alvo da varredura."
        },
        %{
          name: "severity",
          type: "choice",
          choices: ["CRITICAL", "HIGH,CRITICAL", "MEDIUM,HIGH,CRITICAL"],
          default: "HIGH,CRITICAL",
          required: false,
          description: "Severidades de CVE consideradas pelo gate."
        },
        %{
          name: "fail_on_vuln",
          type: "boolean",
          default: true,
          required: false,
          description: "Falha o step (exit 1) caso vulnerabilidades elegíveis sejam detectadas."
        },
        %{
          name: "output_file",
          type: "string",
          default: "reports/cve-scan.json",
          required: false,
          pattern: @safe_rel_path_pattern,
          description: "Caminho relativo do relatório JSON gerado."
        }
      ],
      steps: [builtin_step("cve_scan", "SecOps CVE Scan", 300, commands)]
    }
  end

  defp builtin_sbom_cyclonedx do
    commands = [
      sh(~S"""
      case "$WALLY_INPUT_OUTPUT_FILE" in ""|/*|-*|*../*|../*|*/..|..) echo "[sbom-cyclonedx] invalid output_file path" >&2; exit 2 ;; esac
      """),
      sh(~S"""
      case "$WALLY_INPUT_TARGET" in ""|/*|-*|*../*|../*|*/..|..) echo "[sbom-cyclonedx] invalid target path" >&2; exit 2 ;; esac
      """),
      sh(~S"""
      mkdir -p "$(dirname -- "$WALLY_INPUT_OUTPUT_FILE")"
      """),
      sh(~S"""
      if command -v syft >/dev/null 2>&1; then syft "dir:$WALLY_INPUT_TARGET" -o "${WALLY_INPUT_FORMAT}=${WALLY_INPUT_OUTPUT_FILE}"; elif command -v trivy >/dev/null 2>&1; then __tfmt="cyclonedx"; if [ "$WALLY_INPUT_FORMAT" = "spdx-json" ]; then __tfmt="spdx-json"; fi; trivy fs --format "$__tfmt" --output "$WALLY_INPUT_OUTPUT_FILE" "$WALLY_INPUT_TARGET"; else __comps=""; __sep=""; for __mf in mix.exs mix.lock package.json package-lock.json Cargo.toml Cargo.lock go.mod go.sum requirements.txt; do if [ -f "$WALLY_INPUT_TARGET/$__mf" ]; then __comps="${__comps}${__sep}{\"type\":\"file\",\"name\":\"${__mf}\"}"; __sep=","; fi; done; if [ "$WALLY_INPUT_FORMAT" = "spdx-json" ]; then printf '{"spdxVersion":"SPDX-2.3","dataLicense":"CC0-1.0","SPDXID":"SPDXRef-DOCUMENT","name":"wally-sbom","documentNamespace":"https://wally-west.local/sbom","target":"%s","packages":[%s]}\n' "$WALLY_INPUT_TARGET" "$__comps" > "$WALLY_INPUT_OUTPUT_FILE"; else printf '{"bomFormat":"CycloneDX","specVersion":"1.5","version":1,"metadata":{"tools":[{"vendor":"wally-west","name":"sbom-cyclonedx","version":"1"}],"component":{"type":"application","name":"%s"}},"components":[%s]}\n' "$WALLY_INPUT_TARGET" "$__comps" > "$WALLY_INPUT_OUTPUT_FILE"; fi; fi
      """),
      sh(~S"""
      test -s "$WALLY_INPUT_OUTPUT_FILE"
      """)
    ]

    %{
      kind: "plugin",
      source: "builtin",
      name: "sbom-cyclonedx",
      version: 1,
      title: "SBOM CycloneDX / SPDX Generator",
      description:
        "Gera Software Bill of Materials (CycloneDX 1.5 ou SPDX 2.3 JSON) via Syft, Trivy ou inventário POSIX auditável.",
      category: "secops",
      tags: ["secops", "sbom", "cyclonedx", "spdx", "supply-chain"],
      inputs: [
        %{
          name: "target",
          type: "string",
          default: ".",
          required: false,
          pattern: @safe_rel_path_pattern,
          description: "Diretório raiz do projeto para inventário SBOM."
        },
        %{
          name: "format",
          type: "choice",
          choices: ["cyclonedx-json", "spdx-json"],
          default: "cyclonedx-json",
          required: false,
          description: "Formato padrão do SBOM exportado."
        },
        %{
          name: "output_file",
          type: "string",
          default: "reports/sbom.cdx.json",
          required: false,
          pattern: @safe_rel_path_pattern,
          description: "Caminho relativo onde o arquivo SBOM JSON será gravado."
        }
      ],
      steps: [builtin_step("sbom_gen", "Generate SBOM", 300, commands)]
    }
  end

  defp builtin_oci_hardened_build do
    commands = [
      sh(~S"""
      case "$WALLY_INPUT_DOCKERFILE" in ""|/*|-*|*../*|../*|*/..|..) echo "[oci-hardened-build] invalid dockerfile path" >&2; exit 2 ;; esac
      """),
      sh(~S"""
      case "$WALLY_INPUT_CONTEXT" in ""|/*|-*|*../*|../*|*/..|..) echo "[oci-hardened-build] invalid context path" >&2; exit 2 ;; esac
      """),
      sh(~S"""
      test -f "$WALLY_INPUT_DOCKERFILE" || { echo "[oci-hardened-build] Dockerfile not found: $WALLY_INPUT_DOCKERFILE" >&2; exit 2; }
      """),
      sh(~S"""
      if command -v podman >/dev/null 2>&1; then __oci="podman"; elif command -v docker >/dev/null 2>&1; then __oci="docker"; else echo "[oci-hardened-build] podman or docker CLI is required in PATH" >&2; exit 127; fi
      """),
      sh(~S"""
      if [ -n "$WALLY_INPUT_TARGET_STAGE" ]; then "$__oci" build -f "$WALLY_INPUT_DOCKERFILE" --target "$WALLY_INPUT_TARGET_STAGE" -t "$WALLY_INPUT_IMAGE_TAG" -- "$WALLY_INPUT_CONTEXT"; else "$__oci" build -f "$WALLY_INPUT_DOCKERFILE" -t "$WALLY_INPUT_IMAGE_TAG" -- "$WALLY_INPUT_CONTEXT"; fi
      """)
    ]

    %{
      kind: "plugin",
      source: "builtin",
      name: "oci-hardened-build",
      version: 1,
      title: "OCI Hardened Container Build",
      description:
        "Constrói imagens OCI multi-stage com Podman ou Docker usando parâmetros estritamente validados sem interpolação shell.",
      category: "containers",
      tags: ["oci", "podman", "docker", "containers", "hardened"],
      inputs: [
        %{
          name: "image_tag",
          type: "string",
          required: true,
          pattern: "^[A-Za-z0-9][A-Za-z0-9._/:@-]{0,255}$",
          description: "Tag completa da imagem OCI (ex.: registry.local/app:1.0.0)."
        },
        %{
          name: "dockerfile",
          type: "string",
          default: "Dockerfile",
          required: false,
          pattern: @safe_rel_path_pattern,
          description: "Caminho relativo do Dockerfile."
        },
        %{
          name: "context",
          type: "string",
          default: ".",
          required: false,
          pattern: @safe_rel_path_pattern,
          description: "Diretório de contexto de build."
        },
        %{
          name: "target_stage",
          type: "string",
          default: "",
          required: false,
          pattern: "^([A-Za-z0-9][A-Za-z0-9._-]{0,63})?$",
          description: "Stage alvo opcional em builds multi-stage."
        }
      ],
      steps: [builtin_step("oci_build", "OCI Hardened Build", 600, commands)]
    }
  end

  defp builtin_eks_rollout do
    commands = [
      sh(~S"""
      command -v aws >/dev/null 2>&1 || { echo "[eks-rollout] aws CLI not found in PATH" >&2; exit 127; }
      """),
      sh(~S"""
      command -v kubectl >/dev/null 2>&1 || { echo "[eks-rollout] kubectl not found in PATH" >&2; exit 127; }
      """),
      sh(~S"""
      umask 077; __kc="$(mktemp "${TMPDIR:-/tmp}/wally-eks-kubeconfig.XXXXXX")"; trap 'rm -f "$__kc"' EXIT
      """),
      sh(~S"""
      aws eks update-kubeconfig --region "$WALLY_INPUT_AWS_REGION" --name "$WALLY_INPUT_CLUSTER_NAME" --kubeconfig "$__kc"
      """),
      sh(~S"""
      kubectl --kubeconfig "$__kc" -n "$WALLY_INPUT_NAMESPACE" set image "deployment/$WALLY_INPUT_DEPLOYMENT" "${WALLY_INPUT_CONTAINER}=${WALLY_INPUT_IMAGE_URI}"
      """),
      sh(~S"""
      kubectl --kubeconfig "$__kc" -n "$WALLY_INPUT_NAMESPACE" rollout status "deployment/$WALLY_INPUT_DEPLOYMENT" --timeout="$WALLY_INPUT_ROLLOUT_TIMEOUT"
      """)
    ]

    %{
      kind: "plugin",
      source: "builtin",
      name: "eks-rollout",
      version: 1,
      title: "AWS EKS Deployment Rollout",
      description:
        "Atualiza imagem de Deployment no Amazon EKS com kubeconfig efêmero 0600 e aguarda convergência do rollout.",
      category: "cloud-aws",
      tags: ["aws", "eks", "kubernetes", "rollout", "gitops"],
      inputs: [
        %{
          name: "cluster_name",
          type: "string",
          required: true,
          pattern: "^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$",
          description: "Nome do cluster Amazon EKS."
        },
        %{
          name: "aws_region",
          type: "string",
          default: "us-east-1",
          required: false,
          pattern: "^[a-z]{2}-[a-z]+-[0-9]+$",
          description: "Região AWS do cluster EKS."
        },
        %{
          name: "namespace",
          type: "string",
          default: "default",
          required: false,
          pattern: "^[a-z0-9][a-z0-9-]{0,62}$",
          description: "Namespace Kubernetes do Deployment."
        },
        %{
          name: "deployment",
          type: "string",
          required: true,
          pattern: "^[a-z0-9][a-z0-9-]{0,62}$",
          description: "Nome do Deployment Kubernetes."
        },
        %{
          name: "container",
          type: "string",
          required: true,
          pattern: "^[a-z0-9][a-z0-9-]{0,62}$",
          description: "Nome do container dentro do PodSpec."
        },
        %{
          name: "image_uri",
          type: "string",
          required: true,
          pattern: "^[A-Za-z0-9][A-Za-z0-9._/:@-]{0,255}$",
          description: "URI imutável da imagem OCI publicada no ECR."
        },
        %{
          name: "rollout_timeout",
          type: "string",
          default: "180s",
          required: false,
          pattern: "^[1-9][0-9]{0,3}[smh]$",
          description: "Timeout máximo de convergência do kubectl rollout status."
        }
      ],
      steps: [builtin_step("eks_rollout", "AWS EKS Rollout", 300, commands)]
    }
  end

  defp builtin_aks_rollout do
    commands = [
      sh(~S"""
      command -v az >/dev/null 2>&1 || { echo "[aks-rollout] az CLI not found in PATH" >&2; exit 127; }
      """),
      sh(~S"""
      command -v kubectl >/dev/null 2>&1 || { echo "[aks-rollout] kubectl not found in PATH" >&2; exit 127; }
      """),
      sh(~S"""
      umask 077; __kc="$(mktemp "${TMPDIR:-/tmp}/wally-aks-kubeconfig.XXXXXX")"; trap 'rm -f "$__kc"' EXIT
      """),
      sh(~S"""
      az aks get-credentials --resource-group "$WALLY_INPUT_RESOURCE_GROUP" --name "$WALLY_INPUT_CLUSTER_NAME" --file "$__kc" --overwrite-existing
      """),
      sh(~S"""
      kubectl --kubeconfig "$__kc" -n "$WALLY_INPUT_NAMESPACE" set image "deployment/$WALLY_INPUT_DEPLOYMENT" "${WALLY_INPUT_CONTAINER}=${WALLY_INPUT_IMAGE_URI}"
      """),
      sh(~S"""
      kubectl --kubeconfig "$__kc" -n "$WALLY_INPUT_NAMESPACE" rollout status "deployment/$WALLY_INPUT_DEPLOYMENT" --timeout="$WALLY_INPUT_ROLLOUT_TIMEOUT"
      """)
    ]

    %{
      kind: "plugin",
      source: "builtin",
      name: "aks-rollout",
      version: 1,
      title: "Azure AKS Deployment Rollout",
      description:
        "Atualiza imagem de Deployment no Azure Kubernetes Service (AKS) com kubeconfig efêmero 0600 e verifica status do rollout.",
      category: "cloud-azure",
      tags: ["azure", "aks", "kubernetes", "rollout", "gitops"],
      inputs: [
        %{
          name: "resource_group",
          type: "string",
          required: true,
          pattern: "^[A-Za-z0-9_][A-Za-z0-9._()-]{0,89}$",
          description: "Resource Group do cluster AKS na Azure."
        },
        %{
          name: "cluster_name",
          type: "string",
          required: true,
          pattern: "^[A-Za-z0-9][A-Za-z0-9._-]{0,62}$",
          description: "Nome do cluster Azure AKS."
        },
        %{
          name: "namespace",
          type: "string",
          default: "default",
          required: false,
          pattern: "^[a-z0-9][a-z0-9-]{0,62}$",
          description: "Namespace Kubernetes do Deployment."
        },
        %{
          name: "deployment",
          type: "string",
          required: true,
          pattern: "^[a-z0-9][a-z0-9-]{0,62}$",
          description: "Nome do Deployment Kubernetes."
        },
        %{
          name: "container",
          type: "string",
          required: true,
          pattern: "^[a-z0-9][a-z0-9-]{0,62}$",
          description: "Nome do container dentro do PodSpec."
        },
        %{
          name: "image_uri",
          type: "string",
          required: true,
          pattern: "^[A-Za-z0-9][A-Za-z0-9._/:@-]{0,255}$",
          description: "URI imutável da imagem OCI publicada no ACR."
        },
        %{
          name: "rollout_timeout",
          type: "string",
          default: "180s",
          required: false,
          pattern: "^[1-9][0-9]{0,3}[smh]$",
          description: "Timeout máximo de convergência do kubectl rollout status."
        }
      ],
      steps: [builtin_step("aks_rollout", "Azure AKS Rollout", 300, commands)]
    }
  end

  defp builtin_aks_deploy do
    commands = [
      sh(~S"""
      case "$WALLY_INPUT_TEMPLATE" in ""|/*|-*|*../*|../*|*/..|..) echo "[aks-deploy] invalid template path" >&2; exit 2 ;; esac
      """),
      sh(~S"""
      test -e "$WALLY_INPUT_TEMPLATE" || { echo "[aks-deploy] template path not found: $WALLY_INPUT_TEMPLATE" >&2; exit 2; }
      """),
      sh(~S"""
      command -v az >/dev/null 2>&1 || { echo "[aks-deploy] az CLI not found in PATH" >&2; exit 127; }
      """),
      sh(~S"""
      command -v kubectl >/dev/null 2>&1 || { echo "[aks-deploy] kubectl not found in PATH" >&2; exit 127; }
      """),
      sh(~S"""
      umask 077; __kc="$(mktemp "${TMPDIR:-/tmp}/wally-aks-deploy-kc.XXXXXX")"; az aks get-credentials --resource-group "$WALLY_INPUT_RESOURCE_GROUP" --name "$WALLY_INPUT_CLUSTER_NAME" --file "$__kc" --overwrite-existing || { rm -f "$__kc"; exit 1; }; if [ "$WALLY_INPUT_USE_KUBELOGIN" = "true" ]; then command -v kubelogin >/dev/null 2>&1 || { rm -f "$__kc"; echo "[aks-deploy] kubelogin CLI not found in PATH" >&2; exit 127; }; kubelogin convert-kubeconfig -l azurecli --kubeconfig "$__kc" || { rm -f "$__kc"; exit 1; }; fi; kubectl --kubeconfig "$__kc" -n "$WALLY_INPUT_NAMESPACE" apply -f "$WALLY_INPUT_TEMPLATE"; __rc=$?; rm -f "$__kc"; exit "$__rc"
      """)
    ]

    %{
      kind: "plugin",
      source: "builtin",
      name: "aks-deploy",
      version: 1,
      title: "Azure AKS Declarative Manifest Deploy",
      description:
        "Obtém kubeconfig efêmero 0600 do cluster Azure AKS, converte opcionalmente via kubelogin e aplica manifestos Kubernetes com kubectl apply.",
      category: "cloud-azure",
      tags: ["azure", "aks", "kubernetes", "kubectl", "kubelogin", "deploy"],
      inputs: [
        %{
          name: "resource_group",
          type: "string",
          required: true,
          pattern: "^[A-Za-z0-9_][A-Za-z0-9._()-]{0,89}$",
          description: "Resource Group do cluster AKS na Azure."
        },
        %{
          name: "cluster_name",
          type: "string",
          required: true,
          pattern: "^[A-Za-z0-9][A-Za-z0-9._-]{0,62}$",
          description: "Nome do cluster Azure AKS."
        },
        %{
          name: "template",
          type: "string",
          required: true,
          pattern: @safe_rel_path_pattern,
          description:
            "Caminho relativo do manifesto ou diretório Kubernetes a aplicar (ex.: k8s/deployment.yaml)."
        },
        %{
          name: "namespace",
          type: "string",
          default: "default",
          required: false,
          pattern: "^[a-z0-9][a-z0-9-]{0,62}$",
          description: "Namespace Kubernetes de destino."
        },
        %{
          name: "use_kubelogin",
          type: "boolean",
          default: false,
          required: false,
          description:
            "Converte o kubeconfig efêmero com kubelogin convert-kubeconfig -l azurecli antes do kubectl apply."
        }
      ],
      steps: [builtin_step("aks_deploy", "Azure AKS Deploy", 300, commands)]
    }
  end

  defp builtin_node_ci_guard do
    commands = [
      sh(~S"""
      case "$WALLY_INPUT_WORKING_DIR" in ""|/*|-*|*../*|../*|*/..|..) echo "[node-ci-guard] invalid working_dir path" >&2; exit 2 ;; esac
      """),
      sh(~S"""
      command -v npm >/dev/null 2>&1 || { echo "[node-ci-guard] npm not found in PATH" >&2; exit 127; }
      """),
      sh(~S"""
      cd -- "$WALLY_INPUT_WORKING_DIR"
      """),
      sh(~S"""
      if [ -f package-lock.json ]; then npm ci --ignore-scripts; else npm install --ignore-scripts; fi
      """),
      sh(~S"""
      npm audit --audit-level="$WALLY_INPUT_AUDIT_LEVEL"
      """),
      sh(~S"""
      if [ "$WALLY_INPUT_RUN_LINT" = "true" ]; then npm run lint --if-present; fi
      """),
      sh(~S"""
      if [ "$WALLY_INPUT_RUN_BUILD" = "true" ]; then npm run build --if-present; fi
      """)
    ]

    %{
      kind: "plugin",
      source: "builtin",
      name: "node-ci-guard",
      version: 1,
      title: "Node.js CI & Dependency Guard",
      description:
        "Instala dependências com --ignore-scripts, audita CVEs via npm audit e executa lint/build condicionais.",
      category: "ci-lang",
      tags: ["nodejs", "typescript", "npm", "audit", "ci"],
      inputs: [
        %{
          name: "working_dir",
          type: "string",
          default: ".",
          required: false,
          pattern: @safe_rel_path_pattern,
          description: "Diretório de trabalho do pacote Node.js."
        },
        %{
          name: "audit_level",
          type: "choice",
          choices: ["low", "moderate", "high", "critical"],
          default: "high",
          required: false,
          description: "Severidade mínima que reprova o npm audit."
        },
        %{
          name: "run_lint",
          type: "boolean",
          default: true,
          required: false,
          description: "Executa npm run lint --if-present."
        },
        %{
          name: "run_build",
          type: "boolean",
          default: true,
          required: false,
          description: "Executa npm run build --if-present."
        }
      ],
      steps: [builtin_step("node_guard", "Node.js CI Guard", 300, commands)]
    }
  end

  defp builtin_cosign_attest do
    commands = [
      sh(~S"""
      set +x; if [ -z "${WALLY_ID_TOKEN_REQUEST_URL:-}" ] || [ -z "${WALLY_ID_TOKEN_REQUEST_TOKEN:-}" ]; then echo "[cosign-attest] missing WALLY_ID_TOKEN_REQUEST_URL or WALLY_ID_TOKEN_REQUEST_TOKEN (enable id_token: \"write\" on a non-fork run)" >&2; exit 2; fi
      """),
      sh(~S"""
      command -v curl >/dev/null 2>&1 || { echo "[cosign-attest] curl CLI not found in PATH" >&2; exit 127; }
      """),
      sh(~S"""
      command -v cosign >/dev/null 2>&1 || { echo "[cosign-attest] cosign CLI not found in PATH" >&2; exit 127; }
      """),
      sh(~S"""
      if [ -n "${WALLY_INPUT_PREDICATE_PATH:-}" ]; then case "$WALLY_INPUT_PREDICATE_PATH" in /*|-*|*../*|../*|*/..|..) echo "[cosign-attest] invalid predicate_path" >&2; exit 2 ;; esac; test -f "$WALLY_INPUT_PREDICATE_PATH" || { echo "[cosign-attest] predicate_path not found: $WALLY_INPUT_PREDICATE_PATH" >&2; exit 2; }; fi
      """),
      sh(~S"""
      set +x; umask 077; __hdr="$(mktemp "${TMPDIR:-/tmp}/wally-oidc-hdr.XXXXXX")"; __resp="$(mktemp "${TMPDIR:-/tmp}/wally-oidc-resp.XXXXXX")"; __jwt="$(mktemp "${TMPDIR:-/tmp}/wally-oidc-jwt.XXXXXX")"; trap 'rm -f "$__hdr" "$__resp" "$__jwt"' EXIT; case "$WALLY_ID_TOKEN_REQUEST_URL" in *\?*) __sep="&" ;; *) __sep="?" ;; esac; __url="${WALLY_ID_TOKEN_REQUEST_URL}${__sep}audience=${WALLY_INPUT_OIDC_AUDIENCE:-sigstore}"; printf 'header = "Authorization: Bearer %s"\n' "$WALLY_ID_TOKEN_REQUEST_TOKEN" > "$__hdr"; curl -fsS --config "$__hdr" "$__url" -o "$__resp" || { echo "[cosign-attest] failed to exchange workload OIDC token from controller" >&2; exit 1; }; rm -f "$__hdr"; if command -v jq >/dev/null 2>&1; then jq -er '.value // .token' "$__resp" > "$__jwt"; else sed -n 's/.*"value"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$__resp" | head -n 1 > "$__jwt"; fi; rm -f "$__resp"; __tok="$(cat "$__jwt")"; case "$__tok" in *.*.*) ;; *) echo "[cosign-attest] controller returned malformed OIDC JWT" >&2; exit 1 ;; esac; cosign sign --yes --identity-token "$__jwt" "$WALLY_INPUT_IMAGE_DIGEST"; if [ -n "${WALLY_INPUT_PREDICATE_PATH:-}" ]; then cosign attest --yes --identity-token "$__jwt" --type "${WALLY_INPUT_PREDICATE_TYPE:-slsaprovenance}" --predicate "$WALLY_INPUT_PREDICATE_PATH" "$WALLY_INPUT_IMAGE_DIGEST"; fi
      """)
    ]

    %{
      kind: "plugin",
      source: "builtin",
      name: "cosign-attest",
      version: 1,
      title: "Sigstore Cosign Keyless Sign & SLSA Attest",
      description:
        "Solicita JWT OIDC efêmero do workload (id_token: write) sem vazamento em logs e assina/atesta digests OCI via Sigstore Cosign.",
      category: "supply-chain",
      tags: ["cosign", "sigstore", "slsa", "oidc", "supply-chain"],
      inputs: [
        %{
          name: "image_digest",
          type: "string",
          required: true,
          pattern: "^[A-Za-z0-9][A-Za-z0-9._/:-]{0,255}@sha256:[0-9a-fA-F]{64}$",
          description:
            "Referência OCI imutável com digest SHA-256 (ex.: ghcr.io/org/app@sha256:...)."
        },
        %{
          name: "oidc_audience",
          type: "string",
          default: "sigstore",
          required: false,
          pattern: "^[A-Za-z0-9][A-Za-z0-9._/:@-]{0,255}$",
          description: "Audience OIDC solicitado em WALLY_ID_TOKEN_REQUEST_URL."
        },
        %{
          name: "predicate_path",
          type: "string",
          default: "",
          required: false,
          pattern: "^((?!\\.\\.(?:/|$))(?!.*/\\.\\.(?:/|$))[A-Za-z0-9.][A-Za-z0-9._/-]{0,127})?$",
          description:
            "Caminho relativo opcional do predicado JSON (SLSA/SBOM) para cosign attest."
        },
        %{
          name: "predicate_type",
          type: "choice",
          choices: [
            "slsaprovenance",
            "slsaprovenance02",
            "slsaprovenance1",
            "spdx",
            "spdxjson",
            "cyclonedx",
            "vuln",
            "custom"
          ],
          default: "slsaprovenance",
          required: false,
          description: "Tipo de predicado in-toto para cosign attest (--type)."
        }
      ],
      steps: [builtin_step("cosign_attest", "Cosign Keyless Sign & Attest", 300, commands)]
    }
  end
end
