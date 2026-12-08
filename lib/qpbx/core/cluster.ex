defmodule QPBX.Core.Cluster do
  @moduledoc """
  A cell's app servers as one Erlang cluster (`config :qpbx, QPBX.Core.Cluster, nodes:`,
  `QPBX_APP_NODES`, e.g. `qpbx@10.0.0.11`): connects to each one missing, every 5 seconds.
  Phoenix.PubSub then spans the cell (events reach every app server) and `QPBX.Core.Leader`
  elects one server for what runs once.
  """
  use GenServer

  @every_ms 5_000

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "Connects to every configured app server not connected yet (each attempt waits for its answer)."
  @spec connect() :: :ok
  # sobelow_skip ["DOS.StringToAtom"]
  # The names come from the installation's configuration (QPBX_APP_NODES), never a request, and
  # are a handful; Node.connect/1 takes an atom.
  def connect do
    nodes = Application.get_env(:qpbx, __MODULE__, [])[:nodes] || []

    for n <- Enum.map(nodes, &String.to_atom/1),
        n != node(),
        n not in Node.list(),
        do: Node.connect(n)

    :ok
  end

  @impl true
  def init(nil) do
    send(self(), :connect)
    {:ok, nil}
  end

  @impl true
  def handle_info(:connect, s) do
    connect()
    Process.send_after(self(), :connect, @every_ms)
    {:noreply, s}
  end
end
