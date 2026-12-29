defmodule WallyWest.Clock do
  @moduledoc """
  Relógio UTC do motor. Testes injetam `:now_fun` para avançar o prazo do gate
  sem esperar o minuto real.
  """

  def utc_now do
    case Application.get_env(:wally_west, :now_fun) do
      fun when is_function(fun, 0) ->
        case fun.() do
          %DateTime{} = now -> now
          _ -> DateTime.utc_now()
        end

      _ ->
        DateTime.utc_now()
    end
  end
end
