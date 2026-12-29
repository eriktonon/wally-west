defmodule WallyWest.RawBodyReader do
  @moduledoc """
  Lê o corpo bruto HTTP e acumula em `conn.assigns[:raw_body]` para validação
  criptográfica HMAC-SHA256 de webhooks antes do parser JSON consumir o stream.
  """

  def read_body(conn, opts) do
    case Plug.Conn.read_body(conn, opts) do
      {:ok, body, conn} ->
        existing = Map.get(conn.assigns, :raw_body, "")
        conn = Plug.Conn.assign(conn, :raw_body, existing <> body)
        {:ok, body, conn}

      {:more, chunk, conn} ->
        existing = Map.get(conn.assigns, :raw_body, "")
        conn = Plug.Conn.assign(conn, :raw_body, existing <> chunk)
        {:more, chunk, conn}

      {:error, reason} ->
        {:error, reason}
    end
  end
end
