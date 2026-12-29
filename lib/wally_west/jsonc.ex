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

  @spec strip(binary()) :: {:ok, binary()} | {:error, :unterminated_comment}
  def strip(input) when is_binary(input) do
    with {:ok, no_comments} <- strip_comments(input, :outside, []) do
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
