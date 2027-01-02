defmodule WallyWest.Jsonc do
  @moduledoc """
  Parser JSONC puro em Elixir para `.wally.json` (GitOps, catálogo, lint e import).
  Remove comentários `//` e `/* ... */` fora de strings literais (preservando quebras
  de linha) e vírgulas finais antes de `]` ou `}` antes de delegar para `Jason.decode/1`.
  """

  @spec decode(binary()) :: {:ok, term()} | {:error, term()}
  def decode(input) when is_binary(input) do
    with {:ok, stripped} <- strip(input) do
      Jason.decode(stripped)
    end
  end

  def decode(_), do: {:error, :invalid_jsonc}

  @doc """
  Decodifica JSON/JSONC preservando a ordem exata das chaves de todos os objetos
  via `%Jason.OrderedObject{values: [{k, v}, ...]}`.
  """
  @spec decode_ordered(binary()) :: {:ok, term()} | {:error, term()}
  def decode_ordered(input) when is_binary(input) do
    with {:ok, stripped} <- strip(input) do
      Jason.decode(stripped, objects: :ordered_objects)
    end
  end

  def decode_ordered(_), do: {:error, :invalid_jsonc}

  @doc """
  Decodifica uma definição de pipeline JSON/JSONC convertendo objetos em mapas
  Elixir `%{}` normais, exceto preservando `%Jason.OrderedObject{}` nos mapas
  `"jobs"` e `"inputs"` (na raiz ou dentro de `"pipeline"`) para manter a ordem
  exata declarada no arquivo `.wally.json`.
  """
  @spec decode_pipeline(binary()) :: {:ok, term()} | {:error, term()}
  def decode_pipeline(input) when is_binary(input) do
    with {:ok, ordered} <- decode_ordered(input) do
      {:ok, ordered_to_pipeline_term(ordered, :root)}
    end
  end

  def decode_pipeline(_), do: {:error, :invalid_jsonc}

  @doc false
  def ordered_to_plain(term) do
    case term do
      %Jason.OrderedObject{values: values} when is_list(values) ->
        Enum.reduce(values, %{}, fn {k, v}, acc ->
          Map.put(acc, to_string(k), ordered_to_plain(v))
        end)

      list when is_list(list) ->
        Enum.map(list, &ordered_to_plain/1)

      map when is_map(map) and not is_struct(map) ->
        Map.new(map, fn {k, v} -> {to_string(k), ordered_to_plain(v)} end)

      other ->
        other
    end
  end

  defp ordered_to_pipeline_term(%Jason.OrderedObject{values: values}, scope)
       when scope in [:root, :pipeline] do
    Enum.reduce(values, %{}, fn {k, v}, acc ->
      key = to_string(k)

      converted =
        cond do
          scope == :root and key == "pipeline" ->
            ordered_to_pipeline_term(v, :pipeline)

          key in ["jobs", "inputs"] and match?(%Jason.OrderedObject{}, v) ->
            %Jason.OrderedObject{values: inner_pairs} = v

            %Jason.OrderedObject{
              values:
                Enum.map(inner_pairs, fn {ik, iv} ->
                  {to_string(ik), ordered_to_plain(iv)}
                end)
            }

          true ->
            ordered_to_plain(v)
        end

      Map.put(acc, key, converted)
    end)
  end

  defp ordered_to_pipeline_term(other, _scope), do: ordered_to_plain(other)

  @spec strip(binary()) :: {:ok, binary()} | {:error, :unterminated_comment}
  def strip(input) when is_binary(input) do
    unbommed = String.replace_prefix(input, "\uFEFF", "")

    with {:ok, no_comments} <- strip_comments(unbommed, :outside, []) do
      {:ok, strip_trailing_commas(no_comments, :outside, [])}
    end
  end

  # --- Pass 1: String-aware comment stripping ---

  defp strip_comments(<<>>, :outside, acc), do: {:ok, IO.iodata_to_binary(Enum.reverse(acc))}
  defp strip_comments(<<>>, :in_string, acc), do: {:ok, IO.iodata_to_binary(Enum.reverse(acc))}

  defp strip_comments(<<>>, :in_line_comment, acc),
    do: {:ok, IO.iodata_to_binary(Enum.reverse(acc))}

  defp strip_comments(<<>>, :in_block_comment, _acc), do: {:error, :unterminated_comment}

  defp strip_comments(<<?", rest::binary>>, :outside, acc) do
    strip_comments(rest, :in_string, [?" | acc])
  end

  defp strip_comments(<<"//", rest::binary>>, :outside, acc) do
    strip_comments(rest, :in_line_comment, acc)
  end

  defp strip_comments(<<"/*", rest::binary>>, :outside, acc) do
    strip_comments(rest, :in_block_comment, acc)
  end

  defp strip_comments(<<byte, rest::binary>>, :outside, acc) do
    strip_comments(rest, :outside, [byte | acc])
  end

  defp strip_comments(<<?\\, escaped, rest::binary>>, :in_string, acc) do
    strip_comments(rest, :in_string, [escaped, ?\\ | acc])
  end

  defp strip_comments(<<?", rest::binary>>, :in_string, acc) do
    strip_comments(rest, :outside, [?" | acc])
  end

  defp strip_comments(<<byte, rest::binary>>, :in_string, acc) do
    strip_comments(rest, :in_string, [byte | acc])
  end

  defp strip_comments(<<?\n, rest::binary>>, :in_line_comment, acc) do
    strip_comments(rest, :outside, [?\n | acc])
  end

  defp strip_comments(<<?\r, ?\n, rest::binary>>, :in_line_comment, acc) do
    strip_comments(rest, :outside, [?\n, ?\r | acc])
  end

  defp strip_comments(<<_byte, rest::binary>>, :in_line_comment, acc) do
    strip_comments(rest, :in_line_comment, acc)
  end

  defp strip_comments(<<"*/", rest::binary>>, :in_block_comment, acc) do
    strip_comments(rest, :outside, [?\s | acc])
  end

  defp strip_comments(<<?\n, rest::binary>>, :in_block_comment, acc) do
    strip_comments(rest, :in_block_comment, [?\n | acc])
  end

  defp strip_comments(<<?\r, rest::binary>>, :in_block_comment, acc) do
    strip_comments(rest, :in_block_comment, [?\r | acc])
  end

  defp strip_comments(<<_byte, rest::binary>>, :in_block_comment, acc) do
    strip_comments(rest, :in_block_comment, acc)
  end

  # --- Pass 2: String-aware trailing-comma stripping ---

  defp strip_trailing_commas(<<>>, _mode, acc) do
    IO.iodata_to_binary(Enum.reverse(acc))
  end

  defp strip_trailing_commas(<<?", rest::binary>>, :outside, acc) do
    strip_trailing_commas(rest, :in_string, [?" | acc])
  end

  defp strip_trailing_commas(<<?,, rest::binary>>, :outside, acc) do
    if next_non_ws_closer?(rest) do
      strip_trailing_commas(rest, :outside, acc)
    else
      strip_trailing_commas(rest, :outside, [?, | acc])
    end
  end

  defp strip_trailing_commas(<<byte, rest::binary>>, :outside, acc) do
    strip_trailing_commas(rest, :outside, [byte | acc])
  end

  defp strip_trailing_commas(<<?\\, escaped, rest::binary>>, :in_string, acc) do
    strip_trailing_commas(rest, :in_string, [escaped, ?\\ | acc])
  end

  defp strip_trailing_commas(<<?", rest::binary>>, :in_string, acc) do
    strip_trailing_commas(rest, :outside, [?" | acc])
  end

  defp strip_trailing_commas(<<byte, rest::binary>>, :in_string, acc) do
    strip_trailing_commas(rest, :in_string, [byte | acc])
  end

  defp next_non_ws_closer?(<<ws, rest::binary>>) when ws in [?\s, ?\t, ?\r, ?\n] do
    next_non_ws_closer?(rest)
  end

  defp next_non_ws_closer?(<<closer, _rest::binary>>) when closer in [?], ?}], do: true
  defp next_non_ws_closer?(_), do: false
end
