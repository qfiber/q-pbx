defmodule QPBX.Directory.Resellers do
  @moduledoc """
  What the settings (`QPBX.Directory.Settings`) leave out of a reseller: its mail server's password and its
  logos. A cell asks for each with its certificate, for the resellers that have a company in it, and gets
  them only for those a platform admin lets into that cell.
  """
  require Logger
  import Ecto.Query
  alias QPBX.{Billing, Core, Notify, Repo}
  alias QPBX.Core.{Reseller, SharedResellers}
  alias QPBX.Directory.{Cell, Membership, ResellerCell, ResellerMonth}

  ## On the directory

  @doc "The joined cells a reseller may be in, by name."
  @spec cells(String.t()) :: [Cell.t()]
  def cells(reseller_id) do
    Repo.all(
      from c in joined(),
        join: rc in ResellerCell,
        on: rc.cell_id == c.id,
        where: rc.reseller_id == ^reseller_id,
        order_by: c.name
    )
  end

  @doc "Whether it may be in this cell."
  @spec in_cell?(String.t(), Cell.t()) :: boolean()
  def in_cell?(reseller_id, %Cell{id: cell_id}),
    do:
      Repo.exists?(from rc in ResellerCell, where: [reseller_id: ^reseller_id, cell_id: ^cell_id])

  @doc "Ids of the resellers that may be in this cell."
  @spec of_cell(Cell.t()) :: [String.t()]
  def of_cell(%Cell{id: id}),
    do: Repo.all(from rc in ResellerCell, where: rc.cell_id == ^id, select: rc.reseller_id)

  @doc "Notes which resellers may be in this cell in the month of `today`: a company of one taken out or deleted later is billed for it."
  @spec note(Cell.t(), Date.t()) :: :ok
  def note(%Cell{} = cell, today \\ Date.utc_today()) do
    month = Date.beginning_of_month(today)

    rows =
      for {id, name} <- now(cell),
          do: %{cell_id: cell.id, reseller_id: id, month: month, name: name, cell: cell.name}

    Repo.insert_all(ResellerMonth, rows,
      on_conflict: {:replace, [:name]},
      conflict_target: [:cell_id, :reseller_id, :month]
    )

    :ok
  end

  @doc """
  The names of the resellers whose companies in this cell are billed for a month: those that may be in it now or could at
  some time in that month or in the one before; and of any month the deleted ones that were let into it, or into an earlier
  cell of its name: it sends their companies' days until it has heard of the deletion, and bills them itself from the month after.
  """
  @spec noted(Cell.t(), Date.t()) :: %{String.t() => String.t()}
  def noted(%Cell{id: id, name: name} = cell, month) do
    known = for {r, _} <- Core.list_resellers(), do: r.id
    months = [Date.shift(month, month: -1), month]

    from(m in ResellerMonth,
      where:
        (m.cell_id == ^id and m.month in ^months) or
          (m.cell == ^name and m.reseller_id not in ^known),
      order_by: m.month,
      select: {m.reseller_id, m.name}
    )
    |> Repo.all()
    |> Map.new()
    |> Map.merge(now(cell))
  end

  defp now(cell) do
    ids = of_cell(cell)
    for {r, _} <- Core.list_resellers(), r.id in ids, into: %{}, do: {r.id, r.name}
  end

  @doc "Lets a reseller into the joined cells of these names and no other, audited."
  @spec put_cells(Reseller.t(), [String.t()], term()) :: :ok
  def put_cells(%Reseller{id: id} = r, names, actor) do
    {:ok, _} =
      Repo.transaction(fn ->
        # One change at a time, and none beside the removal of a cell.
        joined = Repo.all(from c in joined(), order_by: c.id, lock: "FOR UPDATE")
        before = Enum.map(cells(id), & &1.name)
        chosen = joined |> Enum.filter(&(&1.name in names)) |> Enum.sort_by(& &1.name)
        if Enum.map(chosen, & &1.name) != before, do: replace(r, chosen, actor)
      end)

    :ok
  end

  defp replace(%{id: id} = r, chosen, actor) do
    ids = Enum.map(chosen, & &1.id)
    out = for c <- cells(id), c.id not in ids, do: c.id
    pull = [resellers_out: id]
    Repo.update_all(from(c in Cell, where: c.id in ^(ids ++ out)), pull: pull)
    Repo.update_all(from(c in Cell, where: c.id in ^out), push: pull)

    Repo.delete_all(
      from rc in ResellerCell, where: rc.reseller_id == ^id and rc.cell_id not in ^ids
    )

    # Those that stay keep their counts.
    rows = Enum.map(ids, &%{reseller_id: id, cell_id: &1})
    Repo.insert_all(ResellerCell, rows, on_conflict: :nothing)
    for cell <- chosen, do: note(cell)
    changes = %{cells: Enum.map(chosen, & &1.name)}
    {:ok, _} = Core.audit(actor, "reseller.update", r, changes)
  end

  defp joined, do: from(c in Cell, where: not is_nil(c.joined_at) and is_nil(c.removed_at))

  @doc """
  One part of a reseller (`password`, `logo_light`, `logo_dark`) in base64, nil: it has none; with its mark. The
  same refusal for one that may not be in this cell as for one nobody knows. A password given is audited.
  """
  @spec part(Cell.t(), term(), term()) ::
          {:ok, %{mark: String.t() | nil, value: String.t() | nil}} | {:error, :invalid_request}
  def part(cell, id, part) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         true <- in_cell?(id, cell),
         %Reseller{} = r <- Core.get_reseller(id),
         {:ok, value} <- value(r, part) do
      if part == "password" and value, do: given(r, cell)
      {:ok, %{mark: SharedResellers.mark(r), value: value && Base.encode64(value)}}
    else
      _ -> {:error, :invalid_request}
    end
  end

  defp given(r, cell) do
    details = %{cell: cell.name}
    {:ok, _} = Core.audit({:system, "directory"}, "directory.reseller_password", r, details)
  end

  defp value(r, "password"), do: {:ok, r.smtp_password}
  defp value(%{logo_light: nil}, "logo_light"), do: {:ok, nil}
  defp value(%{logo_dark: nil}, "logo_dark"), do: {:ok, nil}

  # One that cannot be read now is not one it does not have.
  defp value(r, "logo_" <> theme) when theme in ~w(light dark),
    do: with({:ok, _type, logo} <- Notify.brand_logo(r, theme), do: {:ok, logo})

  defp value(_, _), do: :error

  ## In a cell

  @doc """
  After each heartbeat: the copies the directory has no more go once nothing hangs on them, and the
  password and logos of the others are asked for where they are not the last; what fails, again with the next.
  """
  @spec follow() :: :ok
  def follow do
    for r <- SharedResellers.gone(Billing.billed_resellers()),
        do: {:ok, _} = Notify.remove_copied_reseller(r)

    for r <- SharedResellers.wanting(),
        {:error, text} <- [take(r)],
        do: Logger.warning("directory: password and logos of #{r.slug} not taken: #{text}")

    :ok
  end

  defp take(r) do
    with {:ok, password} <- ask(r, "password"),
         :ok <- SharedResellers.put_password(r, password),
         :ok <- take_logo(r, "light"),
         :ok <- take_logo(r, "dark"),
         do: SharedResellers.taken(r)
  end

  defp take_logo(r, theme) do
    with {:ok, logo} <- ask(r, "logo_" <> theme), do: put_logo(r, theme, logo)
  end

  defp put_logo(r, theme, logo) do
    if same?(r, theme, logo) do
      :ok
    else
      case Notify.copy_brand_logo(r, theme, logo) do
        {:ok, _} -> :ok
        {:error, reason} -> {:error, "logo: #{inspect(reason)}"}
      end
    end
  end

  defp same?(%{logo_light: nil}, "light", nil), do: true
  defp same?(%{logo_dark: nil}, "dark", nil), do: true
  defp same?(_, _, nil), do: false
  defp same?(r, theme, logo), do: match?({:ok, _, ^logo}, Notify.brand_logo(r, theme))

  defp ask(%{id: id, directory_mark: mark}, part) do
    case Membership.ask("/directory/reseller", %{id: id, part: part}) do
      {:ok, %{"mark" => ^mark, "value" => nil}} -> {:ok, nil}
      {:ok, %{"mark" => ^mark, "value" => value}} when is_binary(value) -> decoded(value)
      {:ok, %{"mark" => _, "value" => _}} -> {:error, "changed since it was copied"}
      {:ok, _} -> {:error, "unexpected answer"}
      error -> error
    end
  end

  defp decoded(value),
    do: with(:error <- Base.decode64(value), do: {:error, "unexpected answer"})
end
