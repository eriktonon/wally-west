defmodule WallyWest.Junit do
  @moduledoc """
  Lê relatórios JUnit XML do workspace depois do step.
  Parser `:xmerl` do OTP, sem lib Hex. Sem o campo `reports` o coletor não abre arquivo.
  """

  require Record

  Record.defrecordp(
    :xmlElement,
    Record.extract(:xmlElement, from_lib: "xmerl/include/xmerl.hrl")
  )

  Record.defrecordp(
    :xmlAttribute,
    Record.extract(:xmlAttribute, from_lib: "xmerl/include/xmerl.hrl")
  )

  Record.defrecordp(:xmlText, Record.extract(:xmlText, from_lib: "xmerl/include/xmerl.hrl"))

  @max_file_bytes 2 * 1024 * 1024
  @max_cases 2000
  @max_message_bytes 2048
  @max_walk_depth 16
  @parse_max_heap_words 4_000_000
  @parse_timeout_ms 3_000
  @dtd_regex ~r/<!\s*(?:DOCTYPE|ENTITY|ELEMENT|ATTLIST|NOTATION)\b/i

  def empty do
    %{
      status: "ok",
      total: 0,
      failed: 0,
      errors: 0,
      skipped: 0,
      failed_cases: [],
      error: nil
    }
  end

  def collect(workspace, reports) when is_binary(workspace) do
    case junit_globs(reports) do
      nil ->
        nil

      globs ->
        do_collect(workspace, globs)
    end
  end

  def collect(_, _), do: nil

  def aggregate(jobs) when is_list(jobs) do
    jobs
    |> Enum.map(&job_tests/1)
    |> Enum.reject(&is_nil/1)
    |> case do
      [] ->
        empty()

      reports ->
        Enum.reduce(reports, empty(), &merge_report/2)
    end
  end

  def aggregate(_), do: empty()

  defp junit_globs(nil), do: nil

  defp junit_globs(reports) when is_map(reports) and not is_struct(reports) do
    globs = Map.get(reports, :junit) || Map.get(reports, "junit")
    if is_list(globs) and globs != [], do: globs, else: nil
  end

  defp junit_globs(_), do: nil

  defp do_collect(workspace, globs) do
    root = Path.expand(workspace)

    if File.dir?(root) do
      files = list_regular_files(root)

      {matched, refused} =
        Enum.reduce(files, {[], []}, fn {rel, path, kind}, {ok, bad} ->
          if Enum.any?(globs, &glob_match?(rel, &1)) do
            case kind do
              :regular -> {[{rel, path} | ok], bad}
              :symlink_escape -> {ok, [rel | bad]}
              :symlink_inside -> {ok, bad}
            end
          else
            {ok, bad}
          end
        end)

      parse_files(Enum.reverse(matched), Enum.reverse(refused))
    else
      empty()
    end
  end

  defp parse_files(matched, refused) do
    start =
      if refused == [] do
        empty()
      else
        %{empty() | status: "error", error: "symlink fora do workspace"}
      end

    Enum.reduce_while(matched, start, fn {_rel, path}, acc ->
      case read_capped(path) do
        {:error, :too_large} ->
          {:halt, mark_error(acc, "arquivo acima de 2 MiB")}

        {:error, :unreadable} ->
          {:halt, mark_invalid(acc, "XML ilegível")}

        {:ok, body} ->
          case parse_xml(body) do
            {:error, :invalid} ->
              {:halt, mark_invalid(acc, "XML ilegível")}

            {:ok, cases} ->
              next_total = acc.total + length(cases)

              if next_total > @max_cases do
                {:halt, mark_error(acc, "mais de 2000 casos")}
              else
                {:cont, add_cases(acc, cases)}
              end
          end
      end
    end)
  end

  defp read_capped(path) do
    case File.lstat(path) do
      {:ok, %File.Stat{type: :regular, size: size}} when size > @max_file_bytes ->
        {:error, :too_large}

      {:ok, %File.Stat{type: :regular}} ->
        case File.read(path) do
          {:ok, body} when byte_size(body) > @max_file_bytes -> {:error, :too_large}
          {:ok, body} -> {:ok, body}
          {:error, _} -> {:error, :unreadable}
        end

      _ ->
        {:error, :unreadable}
    end
  end

  defp parse_xml(<<0xFE, 0xFF, _::binary>>), do: {:error, :invalid}
  defp parse_xml(<<0xFF, 0xFE, _::binary>>), do: {:error, :invalid}
  defp parse_xml(<<0x00, 0x00, 0xFE, 0xFF, _::binary>>), do: {:error, :invalid}

  defp parse_xml(body) when is_binary(body) do
    if :binary.match(body, <<0>>) != :nomatch or Regex.match?(@dtd_regex, body) do
      {:error, :invalid}
    else
      case :unicode.characters_to_list(body) do
        xml when is_list(xml) ->
          utf8 = List.to_string(xml)

          if Regex.match?(@dtd_regex, utf8) do
            {:error, :invalid}
          else
            scan_xml(xml)
          end

        _ ->
          {:error, :invalid}
      end
    end
  end

  defp scan_xml(xml) do
    parent = self()
    call_ref = make_ref()

    {pid, mon_ref} =
      spawn_monitor(fn ->
        Process.flag(:max_heap_size, %{
          size: @parse_max_heap_words,
          kill: true,
          error_logger: false
        })

        result =
          try do
            {doc, _rest} =
              :xmerl_scan.string(xml,
                quiet: true,
                validation: false,
                fetch_fun: fn _uri, state -> {:ok, {:string, ~c""}, state} end
              )

            {:ok, collect_cases(doc, [])}
          rescue
            _ -> {:error, :invalid}
          catch
            :exit, _ -> {:error, :invalid}
            _, _ -> {:error, :invalid}
          end

        send(parent, {call_ref, result})
      end)

    receive do
      {^call_ref, result} ->
        Process.demonitor(mon_ref, [:flush])
        result

      {:DOWN, ^mon_ref, :process, ^pid, _reason} ->
        {:error, :invalid}
    after
      @parse_timeout_ms ->
        Process.exit(pid, :kill)
        Process.demonitor(mon_ref, [:flush])

        receive do
          {^call_ref, _} -> :ok
        after
          0 -> :ok
        end

        {:error, :invalid}
    end
  end

  defp collect_cases(xmlElement(name: name, content: content, attributes: attrs), acc) do
    tag = local_name(name)

    if tag == "testcase" do
      [testcase(attrs, content) | acc]
    else
      Enum.reduce(content, acc, &collect_cases/2)
    end
  end

  defp collect_cases(_, acc), do: acc

  defp testcase(attrs, content) do
    classname = attr(attrs, "classname")
    name = attr(attrs, "name")
    {status, message} = case_outcome(content)

    %{
      classname: classname,
      name: name,
      status: status,
      message: clip_message(message)
    }
  end

  defp case_outcome(content) do
    Enum.reduce_while(content, {"passed", ""}, fn
      xmlElement(name: name, content: inner, attributes: attrs), _acc ->
        case local_name(name) do
          "failure" -> {:halt, {"failed", failure_message(attrs, inner)}}
          "error" -> {:halt, {"error", failure_message(attrs, inner)}}
          "skipped" -> {:halt, {"skipped", failure_message(attrs, inner)}}
          _ -> {:cont, {"passed", ""}}
        end

      _, acc ->
        {:cont, acc}
    end)
  end

  defp failure_message(attrs, inner) do
    message = attr(attrs, "message")
    text = text_content(inner)

    cond do
      message != "" and text != "" -> message <> "\n" <> text
      message != "" -> message
      true -> text
    end
  end

  defp add_cases(acc, cases) do
    Enum.reduce(cases, acc, fn item, current ->
      current = bump(current, item.status)

      if item.status in ["failed", "error"] do
        failed = %{
          name: display_name(item),
          message: item.message,
          classname: item.classname,
          status: item.status
        }

        %{current | failed_cases: current.failed_cases ++ [failed]}
      else
        current
      end
    end)
  end

  defp bump(acc, "failed"), do: %{acc | total: acc.total + 1, failed: acc.failed + 1}
  defp bump(acc, "error"), do: %{acc | total: acc.total + 1, errors: acc.errors + 1}
  defp bump(acc, "skipped"), do: %{acc | total: acc.total + 1, skipped: acc.skipped + 1}
  defp bump(acc, _), do: %{acc | total: acc.total + 1}

  defp merge_report(report, acc) do
    status =
      worse_status(acc.status, Map.get(report, :status) || Map.get(report, "status") || "ok")

    %{
      status: status,
      total: acc.total + int_field(report, :total),
      failed: acc.failed + int_field(report, :failed),
      errors: acc.errors + int_field(report, :errors),
      skipped: acc.skipped + int_field(report, :skipped),
      failed_cases: acc.failed_cases ++ list_field(report, :failed_cases),
      error: acc.error || string_field(report, :error)
    }
  end

  defp worse_status("invalid", _), do: "invalid"
  defp worse_status(_, "invalid"), do: "invalid"
  defp worse_status("error", _), do: "error"
  defp worse_status(_, "error"), do: "error"
  defp worse_status(_, _), do: "ok"

  defp mark_error(acc, reason) do
    status = if acc.status == "invalid", do: "invalid", else: "error"
    %{acc | status: status, error: acc.error || reason}
  end

  defp mark_invalid(acc, reason) do
    %{acc | status: "invalid", error: acc.error || reason}
  end

  defp job_tests(job) when is_map(job) do
    Map.get(job, :tests) || Map.get(job, "tests")
  end

  defp job_tests(_), do: nil

  defp int_field(map, key) do
    value = Map.get(map, key) || Map.get(map, Atom.to_string(key))
    if is_integer(value) and value >= 0, do: value, else: 0
  end

  defp list_field(map, key) do
    value = Map.get(map, key) || Map.get(map, Atom.to_string(key))
    if is_list(value), do: value, else: []
  end

  defp string_field(map, key) do
    value = Map.get(map, key) || Map.get(map, Atom.to_string(key))
    if is_binary(value) and value != "", do: value, else: nil
  end

  defp display_name(%{classname: classname, name: name}) do
    cond do
      classname != "" and name != "" -> classname <> " " <> name
      name != "" -> name
      classname != "" -> classname
      true -> "testcase"
    end
  end

  defp clip_message(message) when is_binary(message) do
    if byte_size(message) <= @max_message_bytes do
      message
    else
      message
      |> binary_part(0, @max_message_bytes)
      |> trim_invalid_utf8()
    end
  end

  defp clip_message(_), do: ""

  defp trim_invalid_utf8(bin) do
    if String.valid?(bin) do
      bin
    else
      trim_invalid_utf8(binary_part(bin, 0, byte_size(bin) - 1))
    end
  end

  defp attr(attrs, wanted) when is_list(attrs) do
    Enum.find_value(attrs, "", fn
      xmlAttribute(name: name, value: value) ->
        if local_name(name) == wanted, do: attr_value(value), else: nil

      _ ->
        nil
    end)
  end

  defp attr(_, _), do: ""

  defp attr_value(value) when is_list(value), do: List.to_string(value)
  defp attr_value(value) when is_binary(value), do: value
  defp attr_value(_), do: ""

  defp text_content(nodes) when is_list(nodes) do
    nodes
    |> Enum.map(&text_node/1)
    |> Enum.join("")
    |> String.trim()
  end

  defp text_content(_), do: ""

  defp text_node(xmlText(value: value)) when is_list(value), do: List.to_string(value)
  defp text_node(xmlText(value: value)) when is_binary(value), do: value
  defp text_node(_), do: ""

  defp local_name(name) when is_atom(name) do
    name |> Atom.to_string() |> local_name()
  end

  defp local_name(name) when is_binary(name) do
    name |> String.split(":") |> List.last()
  end

  defp local_name(_), do: ""

  defp list_regular_files(root) do
    walk(root, root, "", 0, [])
  end

  defp walk(_root, _dir, _rel, depth, acc) when depth > @max_walk_depth, do: acc

  defp walk(root, dir, rel, depth, acc) do
    case File.ls(dir) do
      {:ok, entries} ->
        Enum.reduce(entries, acc, fn entry, current ->
          path = Path.join(dir, entry)
          child_rel = if rel == "", do: entry, else: rel <> "/" <> entry

          case File.lstat(path) do
            {:ok, %File.Stat{type: :directory}} ->
              walk(root, path, child_rel, depth + 1, current)

            {:ok, %File.Stat{type: :regular}} ->
              [{child_rel, path, :regular} | current]

            {:ok, %File.Stat{type: :symlink}} ->
              kind =
                if symlink_inside_regular?(path, root), do: :symlink_inside, else: :symlink_escape

              [{child_rel, path, kind} | current]

            _ ->
              current
          end
        end)

      _ ->
        acc
    end
  end

  defp symlink_inside_regular?(link, root) do
    case File.read_link(link) do
      {:ok, target} ->
        dest =
          if Path.type(target) == :absolute do
            Path.expand(target)
          else
            Path.expand(target, Path.dirname(link))
          end

        WallyWest.Artifacts.inside_root?(dest, root) and regular_no_follow_chain?(dest, root)

      _ ->
        false
    end
  end

  defp regular_no_follow_chain?(path, root) do
    WallyWest.Artifacts.inside_root?(path, root) and
      match?({:ok, %File.Stat{type: :regular}}, File.lstat(path))
  end

  defp glob_match?(rel, glob) when is_binary(rel) and is_binary(glob) do
    case glob_regex(glob) do
      {:ok, regex} -> Regex.match?(regex, rel)
      _ -> false
    end
  end

  defp glob_match?(_, _), do: false

  defp glob_regex(glob) do
    normalized = glob |> String.trim() |> String.replace("\\", "/")

    pattern =
      normalized
      |> String.split("**/")
      |> Enum.map(&escape_glob_segment/1)
      |> Enum.join("(?:.*/)?")
      |> String.replace("\\*\\*", ".*")

    Regex.compile("^" <> pattern <> "$")
  end

  defp escape_glob_segment(segment) do
    segment
    |> String.graphemes()
    |> Enum.map(fn
      "*" -> "[^/]*"
      "?" -> "[^/]"
      char -> Regex.escape(char)
    end)
    |> Enum.join()
  end
end
