defmodule QPBX.Notify.Push.Breaker do
  @moduledoc """
  Push's circuit breaker: failures in a row are counted in a public ETS table this process
  owns; at 5, requests are skipped for 30 seconds, then one is let through to try again.
  """
  use GenServer

  @table __MODULE__
  @limit 5
  @pause_ms 30_000

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil) do
    :ets.new(@table, [:named_table, :public, write_concurrency: true])
    # nil: closed (the monotonic clock can be negative, so no number means "never").
    :ets.insert(@table, [{:failures, 0}, {:open_until, nil}])
    {:ok, nil}
  end

  @doc "Whether a request may go out now."
  def allow? do
    case :ets.lookup(@table, :open_until) do
      [{:open_until, until}] when is_integer(until) ->
        System.monotonic_time(:millisecond) >= until

      _ ->
        true
    end
  rescue
    ArgumentError -> true
  end

  @doc "Counts a result: success closes the breaker, the 5th failure in a row opens it."
  def record({:error, _}) do
    if :ets.update_counter(@table, :failures, 1) >= @limit do
      :ets.insert(@table, [
        {:failures, 0},
        {:open_until, System.monotonic_time(:millisecond) + @pause_ms}
      ])
    end

    :ok
  rescue
    ArgumentError -> :ok
  end

  def record(_ok) do
    :ets.insert(@table, {:failures, 0})
    :ok
  rescue
    ArgumentError -> :ok
  end

  @doc false
  # Tests: closed again.
  def reset, do: :ets.insert(@table, [{:failures, 0}, {:open_until, nil}])
end
