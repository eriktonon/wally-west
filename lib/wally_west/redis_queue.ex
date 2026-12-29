defmodule WallyWest.RedisQueue do
  @moduledoc """
  Segundo degrau, para um runner em outra máquina. Não sobe no mesmo host.
  """

  def stream, do: "wally_west:jobs"

  def enabled? do
    System.get_env("WALLY_QUEUE") == "redis" and present?("WALLY_REDIS_URL") and remote_host?()
  end

  defp remote_host? do
    case System.get_env("WALLY_RUNNER_HOST") do
      nil -> false
      "" -> false
      "local" -> false
      _host -> true
    end
  end

  defp present?(key) do
    case System.get_env(key) do
      nil -> false
      "" -> false
      _value -> true
    end
  end
end
