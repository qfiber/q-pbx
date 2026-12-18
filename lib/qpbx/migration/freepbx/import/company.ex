defmodule QPBX.Migration.FreePBX.Import.Company do
  @moduledoc """
  Import steps (`QPBX.Migration.FreePBX.Import`): the company-wide pieces. Blocked numbers
  become incoming call rules for the whole company (block), Contact Manager's external contacts
  the company phonebook (matched by name), the default parking lot the company's parking
  (numbers and time; left alone when its numbers would clash). Trunks and outbound routes are
  listed, not taken: here they belong to the platform.
  """
  import QPBX.Migration.FreePBX.Import, only: [item: 5, item: 6, errors: 1, numbers: 3]

  alias QPBX.Core

  def blocked(st) do
    existing =
      for r <- Core.list_inbound_rules(st.scope),
          r.did_id == nil,
          into: MapSet.new(),
          do: r.pattern

    Enum.reduce(st.model.blocked, st, fn b, st ->
      label = b.number <> if(b.description, do: " #{b.description}", else: "")
      attrs = %{match: "number", pattern: b.number, action: "block", name: name(b.description)}

      cond do
        MapSet.member?(existing, b.number) -> item(st, :blocked, label, :exists, [])
        not st.apply -> item(st, :blocked, label, :new, [])
        true -> save(st, :blocked, label, Core.create_inbound_rule(st.scope, attrs, st.actor))
      end
    end)
  end

  defp name(nil), do: nil
  defp name(d), do: String.slice(d, 0, 80)

  def contacts(st) do
    existing = MapSet.new(Core.list_contacts(st.scope), & &1.name)

    Enum.reduce(st.model.contacts, st, fn c, st ->
      label = c.name <> if(c.group, do: " (#{c.group})", else: "")
      {numbers, notes} = numbers(c.numbers, st.rule, "number")
      attrs = %{name: String.slice(c.name, 0, 80), company: name(c.company), numbers: numbers}

      cond do
        MapSet.member?(existing, attrs.name) -> item(st, :contact, label, :exists, [])
        not st.apply -> item(st, :contact, label, status(notes), notes)
        true -> save(st, :contact, label, Core.create_contact(st.scope, attrs, st.actor), notes)
      end
    end)
  end

  def parking(%{model: %{parking: nil}} = st), do: st

  def parking(st) do
    p = st.model.parking

    attrs =
      %{
        number: p.number,
        first_slot: p.first_slot,
        slots: p.slots,
        timeout_seconds: p.timeout_seconds
      }
      |> Map.reject(fn {_k, v} -> is_nil(v) end)

    label = "parking #{p.number}, #{p.slots} spaces from #{p.first_slot}"
    lot = Core.parking(st.scope)

    cond do
      lot.id && Map.take(lot, Map.keys(attrs)) == attrs -> item(st, :parking, label, :exists, [])
      st.apply -> save(st, :parking, label, Core.save_parking(st.scope, attrs, st.actor))
      true -> item(st, :parking, label, :new, [])
    end
  end

  def platform(st) do
    st
    |> then(
      &Enum.reduce(st.model.trunks, &1, fn t, st ->
        item(st, :trunk, t, :skipped, [
          "trunks are the platform's here: it adds the company's numbers to one"
        ])
      end)
    )
    |> then(
      &Enum.reduce(st.model.routes, &1, fn r, st ->
        item(st, :route, r, :skipped, [
          "outbound routes are the platform's here; the plan says where the company may call"
        ])
      end)
    )
  end

  defp save(st, kind, label, result, notes \\ []) do
    case result do
      {:ok, rec} -> item(st, kind, label, status(notes), notes, Map.get(rec, :id))
      {:error, reason} -> item(st, kind, label, :skipped, [errors(reason)])
    end
  end

  defp status([]), do: :new
  defp status(_), do: :partial
end
