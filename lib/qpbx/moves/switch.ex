defmodule QPBX.Moves.Switch do
  @moduledoc """
  A cell's part in the switch, as the directory's row says each time (`QPBX.Directory.MoveSwitch`); `QPBX.Moves.Follow` calls it.

  In the old cell: the company is paused for as long as a try says so, resumed when none does, and gone once it is switched; its phones
  are told, and when the directory says so its copy is removed.
  In the new one: the last changes, then the company and, before the commit, its names, so that either both are here or neither.
  """
  require Logger
  import Ecto.Query
  alias QPBX.{Billing, Core, Directory, Integrations, Provisioning, Telephony}
  alias QPBX.Moves.{Arrival, Check, Late, Move, Prepare}
  alias QPBX.Repo

  # From the pause on: a call that ended just before it still writes its record, recording and message.
  @settle_seconds 10

  @doc "In the old cell, all the moves out of it."
  @spec leave([Move.t()]) :: :ok
  def leave(moves) do
    for %{state: "moved"} = m <- moves, not back_again?(m), do: gone(m)
    trying = for %{state: "moving", hold: true} = m <- moves, do: m
    Enum.each(trying, &pause/1)

    for id <- Core.paused_tenants() -- Enum.map(trying, & &1.organization_id),
        do: Core.resume_tenant_here(id)

    :ok
  end

  # Come back from there since: the directory's answer may be older than that.
  defp back_again?(%{organization_id: id, inserted_at: at}) do
    Repo.exists?(
      from m in Move,
        where: m.organization_id == ^id and m.role == "in" and not is_nil(m.arrived_at),
        where: m.inserted_at >= ^at
    )
  end

  defp gone(%{organization_id: id} = move) do
    case Core.get_tenant(id) do
      %{moved_to: nil} ->
        Core.tenant_gone(id, move.peer, move.peer_address)
        # Those of its phones that fetch their settings: they get the new cell's portal in them.
        in_background({:phones, id}, phones(id))

      %{} = tenant when move.remove ->
        if Late.fetched?(move), do: remove(move, tenant), else: :ok

      nil ->
        finish_removal(move)

      _ ->
        :ok
    end
  end

  # Cut off before its last file.
  defp finish_removal(%{organization_id: id} = move) do
    if Arrival.files_left?(move, :own),
      do: in_background({:removal, id}, fn -> Arrival.forget_all(move) end),
      else: :ok
  end

  defp phones(id), do: fn -> Provisioning.provision_all(id) end

  defp remove(move, %{id: id} = tenant),
    do: if(Check.quiet?(id), do: in_background({:removal, id}, removal(move, tenant)), else: :ok)

  defp removal(move, tenant) do
    fn ->
      :ok = Billing.record_days()
      :ok = Arrival.note_removal(move, Telephony.tenant_files(tenant))

      case Core.remove_moved_tenant(tenant) do
        {:ok, _} ->
          Arrival.forget_all(move)

        {:error, why} ->
          Logger.error("move: the copy of #{tenant.id} is not removed: #{inspect(why)}")
      end
    end
  end

  @doc false
  # Once in the whole cell at a time.
  def in_background(name, fun) do
    {:ok, _} =
      Task.Supervisor.start_child(QPBX.Moves.Tasks, fn ->
        if :global.register_name({__MODULE__, name}, self()) == :yes, do: fun.()
      end)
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
  def enter(move),
    do:
      enter(move, fn ->
        Directory.ask_switch(move.id, move.try, Core.tenant_name_digests(move.organization_id))
      end)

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
    # A cell that has it and forgot the move, having left the directory and joined again.
    case Core.get_tenant(move.organization_id) do
      %{moved_to: nil, moving_at: nil} -> Arrival.settle(move)
      _ -> fetch_and_write(move)
    end
  end

  defp fetch_and_write(move) do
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

    with {:ok, :ok} <- result do
      # The day of the switch is billed by this cell, also when it ends before the next hour.
      in_background({:days, id}, &Billing.record_days/0)
      Core.announce_arrival(id)
    end
  end

  defp words({:no_trunk, _}), do: "it uses a trunk of the old cell for which none is chosen"
  defp words({:not_accepted, what}), do: "the new cell does not accept what came: #{what}"
  defp words({why, what}), do: "the new cell's database does not take it: #{why}, #{what}"

  defp note(move, fields) do
    Repo.update_all(from(m in Move, where: m.id == ^move.id), set: fields)
    :ok
  end
end
