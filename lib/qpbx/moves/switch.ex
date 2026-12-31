defmodule QPBX.Moves.Switch do
  @moduledoc """
  A cell's part in the switch, as the directory's row says each time (`QPBX.Directory.MoveSwitch`); `QPBX.Moves.Follow` calls it.

  In the old cell: the company is paused for as long as a try says so, resumed when none does, and gone once it is switched.
  In the new one: the last changes, then the company and, before the commit, its names, so that either both are here or neither.
  """
  require Logger
  import Ecto.Query
  alias QPBX.{Core, Directory, Integrations, Telephony}
  alias QPBX.Moves.{Arrival, Move, Prepare}
  alias QPBX.Repo

  # From the pause on: a call that ended just before it still writes its record, recording and message.
  @settle_seconds 10

  @doc "In the old cell, all the moves out of it."
  @spec leave([Move.t()]) :: :ok
  def leave(moves) do
    for %{state: "moved"} = m <- moves, do: Core.tenant_gone(m.organization_id, m.peer)
    trying = for %{state: "moving", hold: true} = m <- moves, do: m
    Enum.each(trying, &pause/1)

    for id <- Core.paused_tenants() -- Enum.map(trying, & &1.organization_id),
        do: Core.resume_tenant_here(id)

    :ok
  end

  defp pause(%{try: try, ready_try: try}), do: :ok

  defp pause(%{organization_id: id} = move) do
    if move.end_calls or Telephony.at_work(id) == 0, do: Core.hold_tenant(id)
    if move.end_calls, do: Telephony.end_calls(id)

    with %{moving_at: %DateTime{} = at} <- Core.get_tenant(id),
         true <- DateTime.diff(DateTime.utc_now(), at) >= @settle_seconds,
         0 <- Telephony.at_work(id),
         do: note(move, ready_try: move.try)
  end

  @doc "In the new cell: the last round and the switch. While the old one has it paused."
  @spec enter(Move.t()) :: :ok | {:error, String.t()}
  def enter(move), do: enter(move, fn -> Directory.ask_switch(move.id, move.try) end)

  @doc false
  def enter(move, ask) do
    with :ok <- copy(move) do
      case write(move, ask) do
        {:error, {_, _} = refused} -> give_up(move, words(refused))
        # Over, or not known: the directory's row says it at the next look.
        {:error, :refused} -> {:error, "the try was over"}
        result -> result
      end
    end
  end

  defp copy(move),
    do: with(:ok <- Prepare.catch_up(move), do: note(move, copied_try: move.try))

  defp give_up(move, text) do
    with {:error, why} <- Directory.ask_switch(move.id, move.try, text),
         do:
           Logger.warning(
             "move #{move.id}: the directory does not hear that it failed: #{inspect(why)}"
           )

    {:error, text}
  end

  @doc "In the new cell: it is switched, but the answer was lost, or this cell stopped before the commit."
  @spec arrive(Move.t()) :: :ok | {:error, String.t()}
  def arrive(move) do
    # Restored from a backup of before, this cell does not have it: the old one still does.
    with :ok <- if(move.copied_try == move.try, do: :ok, else: copy(move)),
         {:error, {_, _} = refused} <- write(move, fn -> :ok end),
         do: {:error, words(refused)}
  end

  defp write(%{organization_id: id} = move, last) do
    result =
      Repo.transaction(
        fn ->
          with :ok <- Arrival.write(move, move.trunks),
               :ok <- Core.tenant_arrived(id),
               :ok <- Telephony.take_up_faxes(id),
               :ok <- Integrations.take_up(id),
               :ok <- Arrival.settle(move),
               # Nothing after it but the commit.
               :ok <- last.() do
            :ok
          else
            {:error, reason} -> Repo.rollback(reason)
          end
        end,
        timeout: :infinity
      )

    with {:ok, :ok} <- result, do: Core.announce_arrival(id)
  end

  defp words({:no_trunk, _}), do: "it uses a trunk of the old cell for which none is chosen"
  defp words({why, what}), do: "the new cell's database does not take it: #{why}, #{what}"

  defp note(move, fields) do
    Repo.update_all(from(m in Move, where: m.id == ^move.id), set: fields)
    :ok
  end
end
