defmodule QPBX.Directory.Index do
  @moduledoc """
  The directory's index: which cell a name is in (`QPBX.Core.Reservations` lists the kinds). A cell
  changes its own entries only; of another's it learns that a name is taken, nothing more.
  """
  import Ecto.Query
  alias QPBX.Directory.{Cell, Entry}
  alias QPBX.Repo

  @kinds ~w(slug domain number mac user_email reseller_admin_email api_key scim_token)
  @hashes ~w(api_key scim_token)
  @max_entries 500
  @max_ticket 9_223_372_036_854_775_807

  @type name :: %{kind: String.t(), value: String.t()}

  @doc "The most entries in one request."
  @spec max_entries() :: pos_integer()
  def max_entries, do: @max_entries

  @spec lookup(String.t(), String.t()) :: Cell.t() | nil
  def lookup(kind, value) do
    value = String.downcase(value)

    Repo.one(
      from e in Entry,
        join: c in assoc(e, :cell),
        where: e.kind == ^kind and e.value == ^value,
        select: c
    )
  end

  @doc "All of them or none: `{:ok, taken}`, the names another cell has (none: reserved)."
  @spec reserve(Cell.t(), term(), term()) :: {:ok, [name()]} | {:error, :invalid_request}
  def reserve(cell, entries, ticket) do
    with {:ok, rows} <- rows(cell, entries, ticket) do
      {_, taken} = Repo.transaction(fn -> put_all(cell, rows) end)
      {:ok, taken}
    end
  end

  defp put_all(cell, rows),
    do: with([_ | _] = taken <- put(cell, rows), do: Repo.rollback(taken))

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
  A page of the cell's whole list: what is free is taken, `{:ok, taken}` as in `reserve/3`. With
  the `last` page the cell's entries that were on none go, except ones reserved since `ticket`,
  the same on every page.
  """
  @spec replace(Cell.t(), term(), term(), boolean()) ::
          {:ok, [name()]} | {:error, :invalid_request}
  def replace(cell, entries, ticket, last) do
    with {:ok, rows} <- rows(cell, entries, ticket) do
      taken = put(cell, rows)
      if last, do: Repo.delete_all(older(cell, ticket), timeout: 60_000)
      {:ok, taken}
    end
  end

  defp older(cell, ticket),
    do: from(e in Entry, where: e.cell_id == ^cell.id and e.ticket < ^ticket)

  # The unique key decides between two cells at once; the one that comes second changes no row.
  defp put(cell, rows) do
    ours =
      from e in Entry,
        where: e.cell_id == ^cell.id,
        update: [
          set: [
            organization_id: fragment("EXCLUDED.organization_id"),
            ticket: fragment("greatest(?, EXCLUDED.ticket)", e.ticket)
          ]
        ]

    {_, kept} =
      Repo.insert_all(Entry, rows,
        on_conflict: ours,
        conflict_target: [:kind, :value],
        returning: [:kind, :value]
      )

    Enum.map(rows, &name/1) -- Enum.map(kept, &name/1)
  end

  defp name(%{kind: kind, value: value}), do: %{kind: kind, value: value}

  # Sorted: two requests with the same names wait for each other, never in a circle.
  defp rows(cell, entries, ticket)
       when is_list(entries) and length(entries) <= @max_entries and ticket in 0..@max_ticket do
    rows = Enum.map(entries, &row(&1, cell, ticket))

    if nil in rows,
      do: {:error, :invalid_request},
      else: {:ok, rows |> Enum.uniq_by(&name/1) |> Enum.sort_by(&{&1.kind, &1.value})}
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
