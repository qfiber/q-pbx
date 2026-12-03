defmodule QPBX.Migration.CSV.Rows do
  @moduledoc """
  What the CSV imports share: the run's report (the FreePBX importer's item shape, so the
  portal and API show both the same way), values read from cells, and a file's columns checked
  against the ones an import takes.
  """
  alias QPBX.Core.Formats
  alias QPBX.Migration.FreePBX.Import

  def new(scope, actor, apply?),
    do: %{scope: scope, actor: actor, apply: apply?, items: [], seen: %{}}

  def report(st), do: %{items: Enum.reverse(st.items)}

  def item(st, kind, name, status, notes, id \\ nil),
    do: %{
      st
      | items: [%{kind: kind, name: name, status: status, notes: notes, id: id} | st.items]
    }

  @doc "A note for columns the import does not take (a typo would otherwise go unnoticed)."
  def columns(st, rows, known) do
    unknown =
      rows
      |> Enum.flat_map(&Map.keys(&1.values))
      |> Enum.uniq()
      |> Enum.reject(&(&1 in known or &1 == ""))

    if unknown == [],
      do: st,
      else:
        item(st, :file, "CSV", :partial, [
          "columns not used: #{Enum.join(unknown, ", ")} (the columns are: #{Enum.join(known, ", ")})"
        ])
  end

  @doc "The same key on an earlier line: the line it was on."
  def seen(st, key, line) do
    case st.seen[key] do
      nil -> {:new, %{st | seen: Map.put(st.seen, key, line)}}
      first -> {:again, first}
    end
  end

  def get(row, col), do: Map.get(row.values, col, "")

  @doc "Yes or no: `{:ok, nil}` when empty (the default applies)."
  def bool(""), do: {:ok, nil}

  def bool(v) do
    case String.downcase(v) do
      x when x in ~w(yes y true 1 on) -> {:ok, true}
      x when x in ~w(no n false 0 off) -> {:ok, false}
      _ -> :error
    end
  end

  @doc "An outside number in any form the tenant's numbering takes, as E.164."
  def phone(v, rule), do: Import.to_e164(v, rule)

  @doc "An extension number (2 to 6 digits) as it is, else an outside number as E.164."
  def target(v, rule) do
    if Formats.short_number?(v), do: {:ok, v}, else: phone(v, rule)
  end

  def errors(reason), do: Import.errors(reason)
end
