defmodule QPBX.Core.Leader do
  @moduledoc """
  What runs once per cell (call control, imports, outgoing webhooks, alerts): every app server
  starts this process, one of them holds the global name and runs the children, the others
  watch it and take over when it goes (its node stopped or cut off). A single server is always
  its own leader. `run/4` calls a function on the leader, for state only it holds (live calls,
  where phones are registered).
  """
  use GenServer
  require Logger

  @name __MODULE__
  @check_ms 2_000

  def child_spec(children),
    do: %{id: __MODULE__, start: {__MODULE__, :start_link, [children]}, type: :supervisor}

  def start_link(children), do: GenServer.start_link(__MODULE__, children)

  @doc """
  `apply(mod, fun, args)` on the leader's node: here when this is the leader (or there is none
  yet), otherwise over Erlang distribution.
  """
  @spec run(module(), atom(), list(), timeout()) :: term()
  def run(mod, fun, args, timeout \\ 30_000) do
    case :global.whereis_name(@name) do
      pid when is_pid(pid) and node(pid) != node() ->
        :erpc.call(node(pid), mod, fun, args, timeout)

      _ ->
        apply(mod, fun, args)
    end
  end

  @doc "`run/4` without waiting for the result."
  @spec cast(module(), atom(), list()) :: :ok
  def cast(mod, fun, args) do
    case :global.whereis_name(@name) do
      pid when is_pid(pid) and node(pid) != node() -> :erpc.cast(node(pid), mod, fun, args)
      _ -> apply(mod, fun, args)
    end

    :ok
  end

  @doc "Whether this node runs the once-per-cell children now."
  @spec leader?() :: boolean()
  def leader? do
    case :global.whereis_name(@name) do
      pid when is_pid(pid) -> node(pid) == node()
      :undefined -> false
    end
  end

  @doc """
  Starts a child that chose not to start before (`:ignore`); call it with `run/4`, on the leader.
  Nothing is sent to the leader that one of an older release would not know: only the caller fails.
  """
  @spec start_child(term()) :: {:ok, pid() | :undefined} | {:error, term()}
  def start_child(id) do
    if leader?(),
      do: Supervisor.restart_child(:sys.get_state(:global.whereis_name(@name)).sup, id),
      else: {:error, :no_leader}
  end

  @impl true
  def init(children) do
    Process.flag(:trap_exit, true)
    {:ok, %{children: children, sup: nil, watched: nil}, {:continue, :elect}}
  end

  # A server starting meets the others before its first election: registering alone and meeting
  # them afterwards would make :global end one of two leaders, maybe the one running the calls.
  @impl true
  def handle_continue(:elect, s) do
    QPBX.Core.Cluster.connect()
    :global.sync()
    Process.send_after(self(), :check, @check_ms)
    elect(s)
  end

  # The name can go to another without a word: one that registers just as a cut link comes back
  # takes it on this side too, before :global compares the two halves' names.
  @impl true
  def handle_info(:check, s) do
    Process.send_after(self(), :check, @check_ms)
    elect(s)
  end

  def handle_info({:DOWN, _, :process, pid, _}, %{watched: pid} = s),
    do: elect(%{s | watched: nil})

  # Its children's supervisor gave up: so does this, and the restart elects again.
  def handle_info({:EXIT, sup, reason}, %{sup: sup} = s), do: {:stop, reason, s}
  def handle_info(_msg, s), do: {:noreply, s}

  defp elect(s) do
    me = self()

    case :global.whereis_name(@name) do
      ^me -> {:noreply, s}
      :undefined -> if :global.register_name(@name, me) == :yes, do: lead(s), else: {:noreply, s}
      pid -> follow(s, pid)
    end
  end

  # The children of one that lost the name and has it again went on.
  defp lead(%{sup: nil} = s) do
    Logger.info("cell leader: #{node()}")
    {:ok, sup} = Supervisor.start_link(s.children, strategy: :one_for_one)
    {:noreply, %{s | sup: sup}}
  end

  defp lead(s), do: {:noreply, s}

  defp follow(%{sup: nil, watched: pid} = s, pid), do: {:noreply, s}

  defp follow(%{sup: nil} = s, pid) do
    Process.monitor(pid)
    {:noreply, %{s | watched: pid}}
  end

  defp follow(s, pid) do
    Logger.warning("cell leader no longer: #{node(pid)} is")
    Supervisor.stop(s.sup, :shutdown)
    follow(%{s | sup: nil}, pid)
  end
end
