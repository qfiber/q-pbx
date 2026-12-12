defmodule QPBX.Migration.FreePBX.Import.Wiring do
  @moduledoc """
  Import steps (`QPBX.Migration.FreePBX.Import`): the destinations of the ring groups, IVRs,
  announcements and time conditions this run created (they point at each other, so they come last; existing ones
  are left alone), then the tenant's numbers by number. A destination with no equivalent here
  is left empty and noted; a number not yet on this server is reported.
  """
  import QPBX.Migration.FreePBX.Import,
    only: [annotate: 3, item: 5, real: 1, status: 1, to_e164: 2, errors: 1]

  alias QPBX.Core

  # Each kind's destination fields, by role.
  @fields %{
    no_answer: {:no_answer_type, :no_answer_id, :no_answer_number},
    timeout: {:timeout_type, :timeout_id, :timeout_number},
    invalid: {:invalid_type, :invalid_id, :invalid_number},
    open: {:open_type, :open_id, :open_number},
    closed: {:closed_type, :closed_id, :closed_number},
    next: {:next_type, :next_id, :next_number},
    did: {:destination_type, :destination_id, :destination_number}
  }

  def destinations(st) do
    st
    |> each(:ring_group, st.model.ring_groups, & &1.number, &fields(&2, no_answer: &1.no_answer))
    |> each(:ivr, st.model.ivrs, & &1.id, &ivr_fields/2)
    |> each(
      :announcement,
      Map.get(st.model, :announcements, []),
      & &1.id,
      &fields(&2, next: &1.next)
    )
    |> each(
      :time_condition,
      st.model.time_conditions,
      & &1.id,
      &fields(&2, open: &1.open, closed: &1.closed)
    )
  end

  defp ivr_fields(i, st) do
    {options, n1} = Enum.reduce(i.options, {[], []}, &option(&1, &2, st))
    {attrs, n2} = fields(st, timeout: i.timeout, invalid: i.invalid)
    {Map.put(attrs, :options, options), n1 ++ n2}
  end

  defp option({key, d}, {acc, notes}, st) do
    case target(d, st) do
      {:ok, t} -> {acc ++ [Map.put(t, :key, key)], notes}
      {:skip, note} -> {acc, notes ++ ["key #{key}: #{note}"]}
    end
  end

  # Only records this run created get their destinations.
  defp each(%{apply: false} = st, _kind, _list, _key, _fun), do: st

  defp each(st, kind, list, key, fun) do
    Enum.reduce(list, st, fn obj, st ->
      id = st.ids[kind][key.(obj)]

      if id in st.created do
        {attrs, notes} = fun.(obj, st)
        update(st, kind, id, attrs, notes)
      else
        st
      end
    end)
  end

  defp update(st, kind, id, attrs, notes) do
    case save(st, kind, id, attrs) do
      {:ok, _} when notes == [] -> st
      {:ok, _} -> annotate(st, id, notes)
      {:error, reason} -> annotate(st, id, ["destinations not set: " <> errors(reason)])
    end
  end

  defp save(st, :ring_group, id, attrs),
    do:
      Core.update_ring_group(st.scope, find(Core.list_ring_groups(st.scope), id), attrs, st.actor)

  defp save(st, :ivr, id, attrs),
    do: Core.update_ivr(st.scope, find(Core.list_ivrs(st.scope), id), attrs, st.actor)

  defp save(st, :announcement, id, attrs),
    do:
      Core.update_announcement(
        st.scope,
        find(Core.list_announcements(st.scope), id),
        attrs,
        st.actor
      )

  defp save(st, :time_condition, id, attrs),
    do:
      Core.update_time_condition(
        st.scope,
        find(Core.list_time_conditions(st.scope), id),
        attrs,
        st.actor
      )

  defp find(list, id), do: Enum.find(list, &(&1.id == id))

  # Destination fields for each role given (nil: none), and notes for the ones with no equivalent.
  defp fields(st, roles) do
    Enum.reduce(roles, {%{}, []}, fn
      {_role, nil}, acc ->
        acc

      {role, d}, {attrs, notes} ->
        {t, i, n} = @fields[role]

        case target(d, st) do
          {:ok, dest} ->
            {Map.merge(attrs, %{t => dest.type, i => dest[:id], n => dest[:number]}), notes}

          {:skip, note} ->
            {attrs, notes ++ ["#{role |> to_string() |> String.replace("_", " ")}: #{note}"]}
        end
    end)
  end

  # A model destination as Q-PBX's `%{type, id | number}`.
  defp target(:hangup, _st), do: {:ok, %{type: "hangup"}}

  defp target({kind, ref}, st) when kind in [:extension, :voicemail] do
    case st.ids.extension[ref] do
      nil -> {:skip, "extension #{ref} is not in the backup"}
      id -> {:ok, %{type: to_string(kind), id: real(id)}}
    end
  end

  defp target({kind, ref}, st) when kind in [:ring_group, :ivr, :announcement, :time_condition] do
    case st.ids[kind][ref] do
      nil ->
        {:skip, "#{kind |> to_string() |> String.replace("_", " ")} #{ref} is not in the backup"}

      id ->
        {:ok, %{type: to_string(kind), id: real(id)}}
    end
  end

  defp target({:unsupported, text}, _st), do: {:skip, "#{text} has no equivalent here"}

  ## Numbers

  def dids(st) do
    mine = Map.new(Core.list_dids(st.scope), &{&1.number, &1})
    Enum.reduce(st.model.dids, st, &did(&2, &1, mine))
  end

  defp did(st, d, mine) do
    case to_e164(d.number, st.rule) do
      :error ->
        item(st, :did, d.number, :skipped, ["not a phone number"])

      {:ok, e164} ->
        label =
          Core.Numbers.display(e164, st.rule) <>
            if(d.description, do: " #{d.description}", else: "")

        route(st, d, mine[e164], label)
    end
  end

  defp route(st, _d, nil, label),
    do:
      item(st, :did, label, :skipped, [
        "not on this server yet: the platform adds it to a trunk for this company first"
      ])

  defp route(st, d, did, label) do
    {attrs, notes} = did_destination(d.destination, st)

    notes =
      notes ++
        if d.cid,
          do: [
            "the route only for callers #{d.cid} is not carried over (incoming call rules can do it)"
          ],
          else: []

    if st.apply do
      case Core.set_did_destination(st.scope, did, attrs, st.actor) do
        {:ok, _} -> item(st, :did, label, status(notes), notes)
        {:error, cs} -> item(st, :did, label, :skipped, [errors(cs)])
      end
    else
      item(st, :did, label, status(notes), notes)
    end
  end

  defp did_destination(nil, _st), do: {%{destination_type: nil}, ["it had no destination"]}

  defp did_destination(d, st) do
    case fields(st, did: d) do
      {attrs, []} -> {attrs, []}
      {_attrs, notes} -> {%{destination_type: nil}, notes}
    end
  end
end
