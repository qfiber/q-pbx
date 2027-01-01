defmodule QPBX.Moves.Follow do
  @moduledoc """
  On the cell's leader, once a minute, and every two seconds while a company is switched: tells the directory how the moves go,
  takes the ones it names, and has them go on (`Prepare`, `Switch`). While the directory does not answer they go on as they are; what it names no more is over.
  """
  use GenServer, shutdown: :brutal_kill
  require Logger
  import Ecto.Query
  alias QPBX.{Core, Directory, Events}
  alias QPBX.Moves.{Arrival, Check, Move, Prepare, Switch}
  alias QPBX.Repo

  @interval 60_000
  @soon 2_000
  @told ~w(id rows_total rows_done files_total files_done files_missing prepared_at error)a
  @replaced ~w(peer peer_address peer_certificate state try hold end_calls trunks remove updated_at)a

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

    Process.send_after(self(), :look, if(soon?(), do: @soon, else: @interval))
    {:noreply, state}
  end

  defp soon? do
    Repo.exists?(
      from m in Move,
        where: m.role in ["in", "out"] and is_nil(m.arrived_at),
        where: m.state == "moving" or (m.state == "moved" and m.role == "in")
    )
  end

  @doc "One look."
  @spec look() :: :ok
  def look do
    in_directory? = Directory.membership() != nil
    if in_directory?, do: ask(), else: take([])
    Switch.leave(all("out"))
    for move <- all("in"), do: Prepare.start(move)
    Enum.each(all("gone"), &drop/1)
  end

  # Thousands of files take long, and a company may be paused meanwhile.
  defp drop(move) do
    if Arrival.files_left?(move, :own),
      do: Switch.in_background({:drop, move.id}, fn -> Arrival.drop(move) end),
      else: Arrival.drop(move)
  end

  defp ask do
    dns? = not soon?()

    case Directory.ask_moves(Enum.map(all(["in", "out"]), &said(&1, dns?))) do
      {:ok, moves} -> take(moves)
      {:error, text} -> Logger.debug("moves: the directory does not say: #{text}")
    end
  end

  defp said(%{state: "moved", role: "out"} = m, _), do: Map.put(Check.left(m), :id, m.id)

  defp said(m, dns?) do
    more = if m.role == "in", do: Check.coming(m, dns?), else: Check.leaving(m)

    m
    |> Map.take(@told)
    |> Map.merge(%{ready: m.ready_try, arrived: arrived?(m)})
    |> Map.merge(more)
  end

  # Also in a cell that forgot the move, having left the directory and joined again.
  defp arrived?(%{arrived_at: nil, state: "moved", organization_id: id}),
    do: Core.get_tenant(id) != nil

  defp arrived?(m), do: m.arrived_at != nil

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
          on_conflict: {:replace, @replaced},
          conflict_target: :id
        )
      end

      unless known, do: phones_differ(m)
    end

    for {id, m} <- here, not Enum.any?(moves, &(&1.id == id)) do
      audit("move.ended", m)
      Repo.update_all(from(x in Move, where: x.id == ^id), set: [role: "gone"])
      phones_differ(m)
    end

    :ok
  end

  # Kamailio has the phones of one that leaves register every minute (view `kamailio.domains`).
  defp phones_differ(%{role: "out", organization_id: id}),
    do: Events.publish(%Events.TenantsChanged{tenant_id: id, at: DateTime.utc_now()})

  defp phones_differ(_), do: :ok

  defp read(%{"id" => id, "organization" => org, "role" => role, "peer" => peer} = said)
       when role in ~w(in out) and is_binary(peer) do
    with {:ok, id} <- Ecto.UUID.cast(id), {:ok, org} <- Ecto.UUID.cast(org) do
      %{
        id: id,
        organization_id: org,
        role: role,
        peer: Directory.line(peer),
        peer_address: Directory.line(said["address"]),
        peer_certificate: Directory.line(said["certificate"]),
        state: if(said["state"] in ~w(moving moved), do: said["state"], else: "preparing"),
        try: if(is_integer(said["try"]), do: said["try"], else: 0),
        hold: said["hold"] == true,
        end_calls: said["end_calls"] == true,
        remove: said["remove"] == true,
        trunks: trunks(said["trunks"])
      }
    else
      _ -> nil
    end
  end

  defp read(_), do: nil

  defp trunks(%{} = chosen),
    do: for({<<_::288>> = theirs, <<_::288>> = ours} <- chosen, into: %{}, do: {theirs, ours})

  defp trunks(_), do: %{}

  defp all(roles),
    do: Repo.all(from m in Move, where: m.role in ^List.wrap(roles), order_by: m.inserted_at)

  defp audit(action, move) do
    details = %{organization: move.organization_id, role: move.role, cell: move.peer}
    {:ok, _} = Core.audit({:system, "directory"}, action, nil, details)
  end
end
