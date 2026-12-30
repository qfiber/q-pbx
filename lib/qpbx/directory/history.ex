defmodule QPBX.Directory.History do
  @moduledoc """
  The alerts and the audit log of all cells and of the directory itself (G-7), a page at a time: every cell is asked for
  its newest rows after the same place, which is the last row of the page before, whichever cell that came from. So no
  row is lost or repeated, however many each has. The answers are read as untrusted (`rows/3`).
  """
  alias QPBX.Directory.{Cells, Questions}
  alias QPBX.Notify.Catalogue

  @page 100
  @states ~w(open acknowledged resolved)
  # As the audit page shows of one change.
  @most_changes 6
  @most_change 60
  # Seconds.
  @ahead 300

  @typedoc "`{open?, at, id}`: an audit entry is never open."
  @type place :: {boolean(), DateTime.t(), String.t()}

  @doc """
  The page after `params.before` (as `older` of the one before, or nil): `rows`, `older` (nil: the last page) and the
  names of the silent cells. `own` answers the same question here, given what a cell is sent. With `params.cell` only
  that cell's, or for `:directory` those here.
  """
  @spec page(String.t(), map(), (map() -> {:ok, map()} | :error), term()) :: map()
  def page(question, params, own, by) do
    {only, params} = params |> Map.put(:limit, @page + 1) |> Map.pop(:cell)

    answers =
      if only == :directory, do: [], else: Questions.ask(question, params, by, only)

    here = if only in [nil, :directory], do: here(question, params, own), else: []

    given = for {cell, {:ok, rows}} <- answers, row <- rows, do: Map.put(row, :cell, cell.name)

    {rows, more} =
      (Enum.map(here, &Map.put(&1, :cell, nil)) ++ given)
      |> Enum.sort_by(&order/1, :desc)
      |> Enum.split(@page)

    %{
      rows: rows,
      older: if(more != [], do: rows |> List.last() |> place() |> text()),
      answered: for({cell, {:ok, _}} <- answers, do: cell.name),
      silent: for({cell, {:error, why}} <- answers, do: {cell.name, why})
    }
  end

  # As a cell's: through JSON and the same reader.
  defp here(question, params, own) do
    {:ok, here} = params |> plain() |> own.()
    {:ok, here} = rows(question, plain(here), params)
    here
  end

  defp plain(map), do: map |> Jason.encode!() |> Jason.decode!()

  ## The place in the list

  defp place(row), do: {row[:state] == "open", row.inserted_at, row.id}

  # As the database orders them.
  defp order(%{} = row), do: row |> place() |> order()
  defp order({open?, at, id}), do: {open?, DateTime.to_unix(at, :microsecond), id}

  defp text({open?, at, id}), do: Enum.join([open?, DateTime.to_iso8601(at), id], "|")

  @doc "Reads a place written by `page/3`; nil: from the first row."
  @spec read_place(term()) :: {:ok, place() | nil} | :error
  def read_place(nil), do: {:ok, nil}

  def read_place(text) when is_binary(text) do
    with [open, at, id] when open in ~w(true false) <- String.split(text, "|"),
         {:ok, at} <- time(at),
         {:ok, id} <- Ecto.UUID.cast(id),
         do: {:ok, {open == "true", at, id}},
         else: (_ -> :error)
  end

  def read_place(_), do: :error

  # A year that every time zone and date format can show.
  defp time(text) when is_binary(text) do
    case DateTime.from_iso8601(text) do
      {:ok, %{year: year} = at, _} when year in 2000..2999 ->
        {:ok, %{at | microsecond: {elem(at.microsecond, 0), 6}}}

      _ ->
        :error
    end
  end

  defp time(_), do: :error

  ## An answer

  @doc "A cell's rows: all of the shape, the reseller, the filters and the place asked for, or `:error`."
  @spec rows(String.t(), map(), map()) :: {:ok, [map()]} | :error
  def rows(question, %{"rows" => rows}, %{limit: limit} = params)
      when is_list(rows) and length(rows) <= limit do
    with {:ok, before} <- read_place(params[:before]) do
      rows = Enum.map(rows, &row(question, &1, params, before))
      if nil in rows, do: :error, else: {:ok, Enum.uniq_by(rows, & &1.id)}
    end
  end

  def rows(_, _, _), do: :error

  defp row(question, %{"id" => id, "at" => at} = given, params, before) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         {:ok, at} <- time(at),
         # From a clock ahead of ours it would stay on top.
         true <- DateTime.diff(at, DateTime.utc_now()) <= @ahead,
         %{} = fields <- fields(question, given),
         row = Map.merge(fields, %{id: id, inserted_at: at}),
         true <- before == nil or order(row) < order(before),
         true <- asked_for?(given, params) do
      row
    else
      _ -> nil
    end
  end

  defp row(_, _, _, _), do: nil

  defp asked_for?(given, params) do
    Enum.all?(
      [
        reseller: "reseller_id",
        tenant: "tenant_id",
        state: "state",
        category: "category",
        severity: "severity"
      ],
      fn {param, field} -> params[param] == nil or params[param] == given[field] end
    )
  end

  defp fields("alerts", %{
         "state" => state,
         "category" => category,
         "severity" => severity,
         "count" => count,
         "company" => company,
         "texts" => texts
       })
       when state in @states and count in 1..1_000_000_000 do
    texts = Cells.texts(texts)

    if category in Catalogue.categories() and severity in Catalogue.severities() and texts do
      %{
        state: state,
        category: category,
        severity: severity,
        count: count,
        company: Cells.line(company),
        texts: Map.new(texts, fn {code, text} -> {code, List.to_tuple(text)} end)
      }
    end
  end

  # As `QPBX.Web.AuditTable` takes an entry; the names are all that is known of who and what.
  defp fields("audit", %{"action" => action, "actor_type" => type, "changes" => changes} = given)
       when is_binary(action) and is_binary(type) and is_list(changes) and
              length(changes) <= @most_changes do
    changes = Enum.map(changes, &change/1)

    if nil not in changes do
      %{
        action: Cells.line(action),
        actor_type: Cells.line(type),
        actor_label: Cells.line(given["actor"]),
        actor_id: nil,
        target_id: given["id"],
        target_label: Cells.line(given["target"]),
        tenant_id: if(given["removed"] != true and given["company"], do: given["id"]),
        tenant_label: Cells.line(given["company"]),
        changes: changes
      }
    end
  end

  defp fields(_, _), do: nil

  defp change([field, value]) when is_binary(field) and is_boolean(value),
    do: {Cells.line(field, @most_change), value}

  defp change([field, value]) when is_binary(field) and is_binary(value),
    do: {Cells.line(field, @most_change), Cells.line(value, @most_change)}

  defp change(_), do: nil
end
