defmodule QPBX.Billing.LeftOver do
  @moduledoc """
  On a directory: the days that removed cells gave and that are on no approved statement. They can be dropped, for the cell
  to bill, by whole months only: one with an organization of the cell on an approved statement stays, since the cell would
  bill that one again; and so does one the cell also gave under another name. The directory has all of these and bills them.
  """
  import Ecto.Query
  alias QPBX.Billing.{Day, Source, Statement, Statements}
  alias QPBX.{Core, Repo}

  @type t :: %{
          id: String.t(),
          name: String.t(),
          companies: integer(),
          months: [Date.t()],
          stay: [Date.t()]
        }

  @doc """
  Such cells but for the `joined` ones, by name; one invited anew under its name counts as the same. `months` can be dropped,
  with days of so many `companies`; `stay`: those that cannot.
  """
  @spec list([%{:id => String.t(), :name => String.t(), optional(atom()) => term()}]) :: [t()]
  def list(joined) do
    ids = Enum.map(joined, & &1.id)
    names = Enum.map(joined, & &1.name)

    cells =
      from s in Source,
        where: s.cell_id not in ^ids and s.cell not in ^names and not is_nil(s.until),
        distinct: s.cell,
        order_by: [s.cell, desc: s.month],
        select: %{id: s.cell_id, name: s.cell}

    for cell <- Repo.all(cells), {[_ | _] = months, stay} <- [months(cell.name)] do
      companies =
        Repo.one(from d in days(cell.name, months), select: count(d.tenant_id, :distinct))

      Map.merge(cell, %{companies: companies, months: months, stay: stay})
    end
  end

  @doc """
  Drops the days of one, audited; those months are its own to bill, and the drafts are made without them. Should it join
  again, it is asked for them anew. `days`: how many there were.
  """
  @spec drop(t(), term()) ::
          {:ok, %{days: integer(), months: [Date.t()], stay: [Date.t()]}} | {:error, term()}
  def drop(%{name: name}, actor) do
    Repo.transaction(fn ->
      # Nothing is approved meanwhile.
      Statements.lock()
      {months, stay} = months(name)
      remove_drafts(name, months)
      {n, _} = Repo.delete_all(days(name, months))

      Repo.update_all(from(s in Source, where: s.cell == ^name and s.month in ^months),
        set: [elsewhere: true, drafted: false, given: false, until: nil, refused: nil, behind: []]
      )

      dropped = %{days: n, months: months, stay: stay}

      named =
        Map.new(dropped, fn {k, v} ->
          {k, if(k == :days, do: v, else: Enum.map(v, &Date.to_iso8601/1))}
        end)

      {:ok, _} = Core.audit(actor, "billing.days_dropped", nil, Map.put(named, :cell, name))
      dropped
    end)
  end

  # With its companies on them they could still be approved until they are made again.
  defp remove_drafts(name, months) do
    companies = Repo.all(from d in days(name, months), distinct: true, select: d.tenant_id)
    drafts = Repo.all(from s in Statement, where: s.status == "draft" and s.month in ^months)

    for s <- drafts, Enum.any?(s.sections, &(&1.tenant_id in companies)), do: Repo.delete!(s)
  end

  # Those that can be dropped, and those that stay though something of them is on no approved statement.
  defp months(name) do
    approved =
      from s in Statement,
        where: s.status == "approved" and s.month == parent_as(:source).month,
        where:
          s.reseller_id == parent_as(:day).reseller_id or
            (is_nil(parent_as(:day).reseller_id) and s.tenant_id == parent_as(:day).tenant_id),
        where:
          fragment(
            "EXISTS (SELECT 1 FROM unnest(?) x WHERE x->>'tenant_id' = ?::text)",
            s.sections,
            parent_as(:day).tenant_id
          )

    all = from d in of_cell(name), distinct: true, select: as(:source).month
    left = Repo.all(from d in all, where: not exists(approved))
    kept = Repo.all(from d in all, where: exists(approved)) ++ shared(name)
    left |> Enum.sort(Date) |> Enum.split_with(&(&1 not in kept))
  end

  # Given here partly by this cell and partly by the same one under another name: together they are whole.
  defp shared(name) do
    ids = Repo.all(from s in Source, where: s.cell == ^name, distinct: true, select: s.cell_id)

    Repo.all(
      from s in Source,
        where:
          (s.cell != ^name and fragment("? && ?", s.behind, type(^ids, {:array, :binary_id}))) or
            (s.cell == ^name and
               not fragment("? <@ ?", s.behind, type(^ids, {:array, :binary_id}))),
        distinct: true,
        select: s.month
    )
  end

  defp days(name, months), do: from([source: s] in of_cell(name), where: s.month in ^months)

  # Without those the cell approved a statement for.
  defp of_cell(name) do
    from d in Day,
      as: :day,
      join: s in Source,
      as: :source,
      on:
        s.cell_id == d.cell_id and
          s.month == fragment("date_trunc('month', ?)::date", d.day),
      where: s.cell == ^name and not d.billed
  end
end
