defmodule QPBX.Directory.Index do
  @moduledoc """
  The directory's index: which cell a name is in (`QPBX.Core.Reservations` lists the kinds). A cell
  changes its own entries only; of another's it learns that a name is taken, nothing more, and that
  so often an hour (`directory_taken_per_hour`), and it holds `directory_names_per_cell` at most. The names of
  the directory's own resellers and their admins are not in it: both sides look at the other under its lock.
  """
  import Ecto.Query
  require Logger
  alias QPBX.Core
  alias QPBX.Core.HandedUp
  alias QPBX.Directory.{Cell, Cells, Entry, Move, Reservations}
  alias QPBX.Repo

  @kinds ~w(slug domain number mac user_email reseller_admin_email api_key scim_token)
  @hashes ~w(api_key scim_token)
  @max_entries 500
  # Half of a bigint: `put/2` still counts on from it.
  @max_ticket 4_611_686_018_427_387_903
  # One person's email signs in at one cell, whichever kind of account it is.
  @emails ~w(user_email reseller_admin_email)

  @type name :: %{kind: String.t(), value: String.t()}
  @type refused :: :invalid_request | :unknown_cell | :busy | :too_many_taken | :too_many_names

  @doc "The most entries in one request."
  @spec max_entries() :: pos_integer()
  def max_entries, do: @max_entries

  @doc "The cell a name is in; a removed one is nowhere to send anyone."
  @spec lookup(String.t(), String.t()) :: Cell.t() | nil
  def lookup(kind, value) do
    value = String.downcase(value)

    Repo.one(
      from e in Entry,
        join: c in assoc(e, :cell),
        where: e.kind == ^kind and e.value == ^value and is_nil(c.removed_at),
        select: c
    )
  end

  @doc """
  The cell where the person with this email signs in (`kind`: `user_email` or `reseller_admin_email`).
  For an email that no joined cell has, one of them all the same, the same while the cells stay the same, so that the answer
  does not tell. nil: no cell has joined.
  """
  @spec login_cell(String.t(), String.t()) :: Cell.t() | nil
  def login_cell(kind, email) when kind in @emails do
    email = String.downcase(email)
    # Picked for a known email too: both answers take as long.
    picked = pick(kind, email)
    if(fits?(kind, email), do: lookup(kind, email)) || picked
  end

  # The highest keyed hash wins, so a new cell moves only the emails it wins. With the kind in it: one pick for
  # both sign-in pages would show who is known on one of them.
  defp pick(kind, email) do
    secret = Application.fetch_env!(:qpbx, :token_secret)
    joined = from c in Cell, where: not is_nil(c.joined_at) and is_nil(c.removed_at)

    Enum.max_by(
      Repo.all(joined),
      &:crypto.mac(:hmac, :sha256, secret, "login cell:#{&1.id}:#{kind}:#{email}"),
      fn -> nil end
    )
  end

  @doc """
  The cell an API key or SCIM token (`kind`; the key itself) belongs to; with an `organization` the
  one that holds it, its own first if that has any name of it. Any cell can claim an organization, so
  one that several others have changes nothing: the key would go to a cell that is not its own.
  """
  @spec key_cell(String.t(), String.t(), String.t() | nil) :: Cell.t() | nil
  def key_cell(kind, key, organization) when kind in @hashes do
    with %Cell{} = own <- lookup(kind, :sha256 |> :crypto.hash(key) |> Base.encode16()),
         do: holder(organization, own)
  end

  # Every organization has a slug.
  defp holder(organization, own) do
    with {:ok, id} <- Ecto.UUID.cast(organization),
         names = from(e in Entry, where: e.organization_id == ^id),
         slugs = from(e in names, where: e.kind == "slug", select: e.cell_id),
         [%{removed_at: nil} = cell] <- Repo.all(from c in Cell, where: c.id in subquery(slugs)),
         false <- Repo.exists?(from e in names, where: e.cell_id == ^own.id) do
      cell
    else
      _ -> own
    end
  end

  @doc """
  All of them or none: `taken` are the names another cell has (none: reserved), `new` the ones the
  cell did not have before. An entry the cell has keeps its organization.
  """
  @spec reserve(Cell.t(), term(), term()) ::
          {:ok, %{taken: [name()], new: [name()]}} | {:error, refused()}
  def reserve(cell, entries, ticket) do
    with {:ok, rows} <- rows(cell, entries, ticket) do
      write(cell, rows, fn
        %{taken: [_ | _] = taken} ->
          {:ok, %{taken: names(taken), new: []}}

        %{over: [_ | _]} ->
          {:error, :too_many_names}

        %{own: own, new: new} ->
          # Counts on: a release from before this one's answer does not take it.
          put(own ++ new,
            ticket: dynamic([e], fragment("greatest(? + 1, EXCLUDED.ticket)", e.ticket))
          )

          {:ok, %{taken: [], new: names(new)}}
      end)
    end
  end

  @doc """
  Writes something of the directory's own with these names, unless a cell has one of them: `write` runs in the
  transaction that keeps every cell from reserving, which an error of it rolls back.
  """
  @spec beside_cells([{String.t(), String.t()}], (-> result)) ::
          result | {:taken, [{String.t(), String.t()}]}
        when result: {:ok, term()} | {:error, term()}
  def beside_cells(names, write) do
    result =
      Repo.transaction(fn ->
        lock_names()
        cells = names |> with_same() |> cells_with()

        with [] <- Enum.filter(names, &held?(&1, cells)),
             {:ok, written} <- write.() do
          written
        else
          [_ | _] = taken -> Repo.rollback({:taken, taken})
          {:error, reason} -> Repo.rollback(reason)
        end
      end)

    with {:error, {:taken, _} = taken} <- result, do: taken
  end

  @doc "Gives up the cell's own among them, but none reserved again since `ticket`."
  @spec release(Cell.t(), term(), term()) :: :ok | {:error, :invalid_request}
  def release(cell, entries, ticket) do
    with {:ok, rows} <- rows(cell, entries, ticket) do
      for {kind, rows} <- Enum.group_by(rows, & &1.kind, & &1.value) do
        Repo.delete_all(
          from e in older(cell, ticket), where: e.kind == ^kind and e.value in ^rows
        )
      end

      :ok
    end
  end

  @doc """
  A page of the cell's whole list: what is free is taken, `taken` as in `reserve/3`, and `full`
  when some did not fit in what the cell may hold. With the `last` page the cell's entries that were
  on none go, except ones reserved since `ticket`, the same on every page.
  """
  @spec replace(Cell.t(), term(), term(), boolean()) ::
          {:ok, %{taken: [name()], full: boolean()}} | {:error, refused()}
  def replace(cell, entries, ticket, last) do
    with {:ok, rows} <- rows(cell, entries, ticket),
         {:ok, answer} <- write(cell, rows, &replace_page/1) do
      if last, do: Repo.delete_all(older(cell, ticket), timeout: 60_000)
      {:ok, answer}
    end
  end

  defp replace_page(%{own: own, new: new, over: over, taken: taken}) do
    put(own ++ new,
      ticket: dynamic([e], fragment("greatest(?, EXCLUDED.ticket)", e.ticket)),
      organization_id: dynamic(fragment("EXCLUDED.organization_id"))
    )

    {:ok, %{taken: names(taken), full: over != []}}
  end

  # Not those of a company that was just given to it and that it has not written yet (`hand_over/3`).
  defp older(cell, ticket) do
    coming =
      from m in Move,
        where: m.to_cell_id == ^cell.id and m.state == "moved" and is_nil(m.arrived_at),
        select: m.organization_id

    from e in Entry,
      where: e.cell_id == ^cell.id and e.ticket < ^ticket,
      where: is_nil(e.organization_id) or e.organization_id not in subquery(coming)
  end

  @doc "A company's names go from one cell to another, `cell`, whose row the caller has locked, in the caller's transaction. `digests`: the names it has there."
  @spec hand_over(String.t(), String.t(), Cell.t(), [String.t()]) ::
          :ok | {:error, :too_many_names | :not_there | :not_its_own}
  def hand_over(organization_id, from_id, cell, digests) do
    lock_names()

    names =
      from e in Entry, where: e.organization_id == ^organization_id and e.cell_id == ^from_id

    held = Repo.aggregate(from(e in Entry, where: e.cell_id == ^cell.id), :count)

    cond do
      not Repo.exists?(from e in names, where: e.kind == "slug") ->
        {:error, :not_there}

      # What the old cell made up for it, another's number for example.
      Enum.uniq(digests) -- Enum.map(Repo.all(names), &Core.name_digest/1) != [] ->
        {:error, :not_its_own}

      held + Repo.aggregate(names, :count) > Core.platform_limits().directory_names_per_cell ->
        {:error, :too_many_names}

      true ->
        # Newer than a list the new cell may be sending now.
        now = System.os_time(:microsecond)

        Repo.update_all(
          from(e in names, update: [set: [ticket: fragment("greatest(?, ?)", e.ticket, ^now)]]),
          set: [cell_id: cell.id]
        )

        :ok
    end
  end

  # The cell's row stays locked, so two of its requests at once count each other. A refusal is committed too: it was
  # counted.
  defp write(cell, rows, fun) do
    Cells.alone(cell, fn cell ->
      limits = Core.platform_limits()
      cell = new_hour(cell)

      with :ok <- charge(cell, 0, limits),
           names = sort(cell, rows, limits.directory_names_per_cell),
           :ok <- charge(cell, length(names.taken), limits),
           do: fun.(names)
    end)
  end

  defp new_hour(cell) do
    now = DateTime.utc_now(:second)

    if cell.taken_since && DateTime.diff(now, cell.taken_since) < 3600,
      do: cell,
      else: %{cell | taken_since: now, taken_count: 0}
  end

  # Past the most nothing is answered for the rest of the hour, free or taken: either would tell.
  defp charge(%{taken_count: count}, _, %{directory_taken_per_hour: most}) when count > most,
    do: {:error, :too_many_taken}

  defp charge(_cell, 0, _limits), do: :ok

  defp charge(cell, taken, %{directory_taken_per_hour: most}) do
    count = min(cell.taken_count + taken, most + 1)

    Repo.update_all(from(c in Cell, where: c.id == ^cell.id),
      set: [taken_since: cell.taken_since, taken_count: count]
    )

    if count > most do
      Logger.warning("directory: #{cell.name} asked for too many names of other cells")
      {:ok, _} = Core.audit({:system, "directory"}, "directory.taken_limit", cell, %{most: most})
      {:error, :too_many_taken}
    else
      :ok
    end
  end

  # `own`: the cell has them; `taken`: another has; `new`: free, and `over` those of them too many.
  defp sort(cell, rows, most) do
    held = Repo.aggregate(from(e in Entry, where: e.cell_id == ^cell.id), :count)

    # Until the end of the transaction, so that what is free stays free, an email in both its kinds.
    # shortcut: one change at a time over all cells, lock per name when cells wait for each other
    lock_names()
    cells = holders(rows, cell)
    {own, others} = Enum.split_with(rows, &(cells[key(&1)] == cell.id))

    {taken, free} =
      Enum.split_with(others, fn row ->
        Enum.any?(with_same([key(row)]), &(Map.get(cells, &1, cell.id) != cell.id))
      end)

    {new, over} = Enum.split(free, max(most - held, 0))
    near(cell, held, length(new), most, over)
    %{own: own, taken: taken, new: new, over: over}
  end

  defp lock_names, do: Repo.query!("SELECT pg_advisory_xact_lock(hashtext('directory_entries'))")

  # The cell of each name, nil: the directory itself. One a cell had before the directory did stays the cell's.
  defp holders(rows, cell) do
    names = rows |> Enum.map(&key/1) |> with_same()

    # A directory that is a cell of its own has them among that cell's.
    own = if Reservations.member?(), do: [], else: Core.Reservations.shared(names)
    came = came_with(cell, names)

    own
    |> Enum.reject(&(&1 in came))
    |> Map.new(&{&1, nil})
    |> Map.merge(cells_with(names))
  end

  # An admin of a reseller handed up may be a company's user in that cell too, as before.
  defp came_with(%{hand_up: "done"}, names) do
    emails = for {"reseller_admin_email", email} <- names, do: email
    for email <- HandedUp.emails(emails), do: {"reseller_admin_email", email}
  end

  defp came_with(_, _), do: []

  defp cells_with(names) do
    kinds = names |> Enum.map(&elem(&1, 0)) |> Enum.uniq()
    values = names |> Enum.map(&elem(&1, 1)) |> Enum.uniq()
    names = from e in Entry, where: e.kind in ^kinds and e.value in ^values
    Map.new(Repo.all(from e in names, select: {{e.kind, e.value}, e.cell_id}))
  end

  defp held?(name, cells), do: Enum.any?(with_same([name]), &cells[&1])

  defp with_same(names), do: for({kind, value} <- names, same <- same(kind), do: {same, value})

  defp same(kind) when kind in @emails, do: @emails
  defp same(kind), do: [kind]

  defp key(%{kind: kind, value: value}), do: {kind, value}

  defp near(cell, held, _new, most, [_ | _]),
    do: Logger.warning("directory: #{cell.name} holds #{held} names, no more than #{most} fit")

  defp near(cell, held, new, most, []) do
    near = div(most * 9, 10)

    if held < near and held + new >= near,
      do: Logger.warning("directory: #{cell.name} holds #{held + new} of at most #{most} names")
  end

  defp put(rows, changes) do
    Repo.insert_all(Entry, rows,
      on_conflict: from(Entry, update: ^[set: changes]),
      conflict_target: [:kind, :value]
    )
  end

  defp names(rows), do: Enum.map(rows, &name/1)
  defp name(%{kind: kind, value: value}), do: %{kind: kind, value: value}

  defp rows(cell, entries, ticket)
       when is_list(entries) and length(entries) <= @max_entries and ticket in 0..@max_ticket do
    rows = Enum.map(entries, &row(&1, cell, ticket))

    if nil in rows,
      do: {:error, :invalid_request},
      else: {:ok, Enum.uniq_by(rows, &name/1)}
  end

  defp rows(_cell, _entries, _ticket), do: {:error, :invalid_request}

  defp row(%{"kind" => kind, "value" => value} = entry, cell, ticket)
       when kind in @kinds and is_binary(value) do
    organization = entry["organization"]

    with true <- fits?(kind, value),
         {:ok, organization} <-
           if(organization, do: Ecto.UUID.cast(organization), else: {:ok, nil}) do
      %{
        kind: kind,
        value: String.downcase(value),
        cell_id: cell.id,
        organization_id: organization,
        ticket: ticket,
        inserted_at: DateTime.utc_now(:second)
      }
    else
      _ -> nil
    end
  end

  defp row(_entry, _cell, _ticket), do: nil

  # A key or token itself never gets in, only its SHA-256.
  defp fits?(kind, value) when kind in @hashes, do: value =~ ~r/\A[0-9a-f]{64}\z/
  defp fits?(_, value), do: String.length(value) in 1..255 and not String.contains?(value, "\0")
end
