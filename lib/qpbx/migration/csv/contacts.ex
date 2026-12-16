defmodule QPBX.Migration.CSV.Contacts do
  @moduledoc """
  The company phonebook from a CSV file (#50), a row each: `name, company, numbers, speed_dial`.
  `numbers` holds up to five, separated by commas, semicolons or `|` (the first is the main
  number), read as the company's numbering takes them. A contact whose name is already in the
  phonebook (case not counted) takes the row's values, so an exported file can be edited and
  imported again; a column the file does not have leaves that value as it is. A row with a value
  that does not fit is not imported.
  """
  import QPBX.Migration.CSV.Rows
  alias QPBX.Core
  alias QPBX.Migration.CSV

  @columns ~w(name company numbers speed_dial)

  def columns, do: @columns

  @doc "A template: the header and two example rows."
  def template do
    CSV.line(@columns) <>
      CSV.line(["Dana Levi", "Acme", "+447700900123; +442079460123", "55"]) <>
      CSV.line(["Taxi", "", "039990002", ""])
  end

  def run(scope, rows, actor, apply?) do
    ctx = %{
      rule: Core.number_rule(scope),
      existing: Map.new(Core.list_contacts(scope), &{String.downcase(&1.name), &1})
    }

    st = scope |> new(actor, apply?) |> columns(rows, @columns)
    rows |> Enum.reduce(st, &row(&2, &1, ctx)) |> report()
  end

  defp row(st, r, ctx) do
    name = get(r, "name")

    case seen(st, String.downcase(name), r.line) do
      {:again, first} ->
        item(st, :contact, name, :skipped, ["line #{r.line}: name also on line #{first}"])

      {:new, st} ->
        case attrs(r, ctx.rule) do
          {:ok, attrs} -> save(st, name, attrs, ctx.existing[String.downcase(name)], r.line)
          {:error, note} -> item(st, :contact, name, :skipped, ["line #{r.line}: #{note}"])
        end
    end
  end

  # Only the file's columns: a file without one leaves that value of a contact as it is.
  defp attrs(r, rule) do
    with {:ok, numbers} <- numbers(r, rule) do
      attrs =
        for {col, key} <- [{"name", :name}, {"company", :company}, {"speed_dial", :speed_dial}],
            Map.has_key?(r.values, col),
            into: %{},
            do: {key, get(r, col)}

      {:ok, if(numbers, do: Map.put(attrs, :numbers, numbers), else: attrs)}
    end
  end

  defp numbers(r, _rule) when not is_map_key(r.values, "numbers"), do: {:ok, nil}

  defp numbers(r, rule) do
    r
    |> get("numbers")
    |> String.split([",", ";", "|", "\n"], trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.reduce_while({:ok, []}, fn raw, {:ok, acc} ->
      case phone(raw, rule) do
        {:ok, e164} -> {:cont, {:ok, acc ++ [e164]}}
        :error -> {:halt, {:error, "numbers: #{inspect(raw)} is not a phone number"}}
      end
    end)
  end

  defp save(st, name, attrs, existing, line) do
    cs = Core.change_contact(existing || %Core.Contact{tenant_id: st.scope.tenant_id}, attrs)

    {status, note} =
      if existing, do: {:exists, ["already here: takes this row's values"]}, else: {:new, []}

    cond do
      not cs.valid? -> item(st, :contact, name, :skipped, ["line #{line}: " <> errors(cs)])
      not st.apply -> item(st, :contact, name, status, note)
      true -> write(st, name, attrs, existing, line, {status, note})
    end
  end

  defp write(st, name, attrs, existing, line, {status, note}) do
    result =
      if existing,
        do: Core.update_contact(st.scope, existing, attrs, st.actor),
        else: Core.create_contact(st.scope, attrs, st.actor)

    case result do
      {:ok, c} -> item(st, :contact, name, status, note, c.id)
      {:error, cs} -> item(st, :contact, name, :skipped, ["line #{line}: " <> errors(cs)])
    end
  end
end
