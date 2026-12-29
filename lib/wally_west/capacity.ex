defmodule WallyWest.Capacity do
  @moduledoc """
  Uma vaga por thread de CPU. Não há pool de threads consumidoras.
  """

  use GenServer

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  def acquire, do: GenServer.call(__MODULE__, :acquire)
  def release(slot), do: GenServer.call(__MODULE__, {:release, slot})
  def inflight, do: GenServer.call(__MODULE__, :inflight)
  def slots, do: GenServer.call(__MODULE__, :slots)
  def reset, do: GenServer.call(__MODULE__, :reset)

  @impl true
  def init(_opts) do
    {:ok, fresh()}
  end

  @impl true
  def handle_call(:acquire, _from, %{free: free} = state) do
    case MapSet.to_list(free) do
      [] ->
        {:reply, :full, state}

      slots ->
        slot = Enum.min(slots)
        {:reply, {:ok, slot}, %{state | free: MapSet.delete(free, slot)}}
    end
  end

  def handle_call({:release, slot}, _from, %{free: free, max: max} = state) do
    free =
      if is_integer(slot) and slot >= 0 and slot < max, do: MapSet.put(free, slot), else: free

    {:reply, :ok, %{state | free: free}}
  end

  def handle_call(:inflight, _from, %{free: free, max: max} = state) do
    {:reply, max - MapSet.size(free), state}
  end

  def handle_call(:slots, _from, %{max: max} = state), do: {:reply, max, state}
  def handle_call(:reset, _from, _state), do: {:reply, :ok, fresh()}

  defp fresh do
    configured = Application.get_env(:wally_west, :scheduler_slots)

    max =
      if is_integer(configured) and configured >= 1,
        do: configured,
        else: System.schedulers_online()

    %{free: MapSet.new(0..(max - 1)), max: max}
  end
end
