defmodule QPBX.Moves.Follow do
  @moduledoc """
  Once a minute on the cell's leader: tells the directory how the moves go, takes the ones it names, and has those into this
  cell go on. While the directory does not answer they go on as they are; what it names no more is over.
  """
  use GenServer, shutdown: :brutal_kill
  require Logger
  import Ecto.Query
  alias QPBX.{Core, Directory}
  alias QPBX.Moves.{Arrival, Move, Prepare}
  alias QPBX.Repo

  @interval 60_000
  @told ~w(id rows_total rows_done files_total files_done files_missing prepared_at error)a

  def start_link(_), do: GenServer.start_link(__MODULE__, nil)

  @impl true
  def init(nil) do
    Process.send_after(self(), :look, 10_000)
    {:ok, nil}
  end

  @impl true
  def handle_info(:look, state) do
    try do
      look()
    catch
      kind, reason -> Logger.error("moves: #{Exception.format_banner(kind, reason)}")
    end

    Process.send_after(self(), :look, @interval)
    {:noreply, state}
  end

  @doc "One look."
  @spec look() :: :ok
  def look do
    in_directory? = Directory.membership() != nil
    if in_directory?, do: ask(), else: take([])
    for move <- all("in"), do: Prepare.start(move)
    Enum.each(all("gone"), &Arrival.drop/1)
  end

  defp ask do
    said = for m <- all("in"), do: Map.take(m, @told)

    case Directory.ask_moves(said) do
      {:ok, moves} -> take(moves)
      {:error, text} -> Logger.debug("moves: the directory does not say: #{text}")
    end
  end

  @doc "These are the moves this cell takes part in: new ones begin, others have changed, the rest are over."
  @spec take([map()]) :: :ok
  def take(named) do
    here = Map.new(all(["in", "out"]), &{&1.id, &1})
    moves = for n <- named, m = read(n), do: m

    for m <- moves do
      known = here[m.id]
      unless known, do: audit("move.started", m)

      if known == nil or Map.take(known, Map.keys(m)) != m do
        Repo.insert!(struct!(Move, m),
          on_conflict: {:replace, [:peer, :peer_address, :peer_certificate, :updated_at]},
          conflict_target: :id
        )
      end
    end

    for {id, m} <- here, not Enum.any?(moves, &(&1.id == id)) do
      audit("move.ended", m)
      Repo.update_all(from(x in Move, where: x.id == ^id), set: [role: "gone"])
    end

    :ok
  end

  defp read(%{"id" => id, "organization" => org, "role" => role, "peer" => peer} = said)
       when role in ~w(in out) and is_binary(peer) do
    with {:ok, id} <- Ecto.UUID.cast(id), {:ok, org} <- Ecto.UUID.cast(org) do
      %{
        id: id,
        organization_id: org,
        role: role,
        peer: Directory.line(peer),
        peer_address: Directory.line(said["address"]),
        peer_certificate: Directory.line(said["certificate"])
      }
    else
      _ -> nil
    end
  end

  defp read(_), do: nil

  defp all(roles),
    do: Repo.all(from m in Move, where: m.role in ^List.wrap(roles), order_by: m.inserted_at)

  defp audit(action, move) do
    details = %{organization: move.organization_id, role: move.role, cell: move.peer}
    {:ok, _} = Core.audit({:system, "directory"}, action, nil, details)
  end
end
