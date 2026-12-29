defmodule WallyWest.Ids do
  @moduledoc false

  def new do
    :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)
  end
end
