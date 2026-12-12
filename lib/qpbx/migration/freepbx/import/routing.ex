defmodule QPBX.Migration.FreePBX.Import.Routing do
  @moduledoc """
  Import steps (`QPBX.Migration.FreePBX.Import`): ring groups, IVRs, announcements and time
  conditions,
  without their destinations (`Import.Wiring` sets those once every record exists). Ring group
  strategies: `ringall` all at once, `hunt` and `memoryhunt` one after another, `random` round
  robin, others all at once (noted). Time conditions take Asterisk's `times|weekdays|monthdays|months`:
  hours and weekdays; dates are noted, not carried over.
  """
  import QPBX.Migration.FreePBX.Import,
    only: [create: 6, exists: 5, item: 5, real: 1, to_e164: 2]

  alias QPBX.Core

  @strategies %{
    "ringall" => "all",
    "ringall-prim" => "all",
    "hunt" => "sequential",
    "hunt-prim" => "sequential",
    "memoryhunt" => "sequential",
    "memoryhunt-prim" => "sequential",
    "random" => "round_robin"
  }

  ## Ring groups

  def ring_groups(st) do
    existing = Map.new(Core.list_ring_groups(st.scope), &{&1.number, &1})

    Enum.reduce(st.model.ring_groups, st, fn g, st ->
      label = "#{g.number} #{g.name}"

      case existing[g.number] do
        %{} = rg -> exists(st, :ring_group, g.number, rg.id, label)
        nil -> ring_group(st, g, label)
      end
    end)
  end

  defp ring_group(st, g, label) do
    {members, notes} = Enum.reduce(g.members, {[], []}, &member(&1, &2, st))

    notes =
      notes ++
        if Map.has_key?(@strategies, g.strategy),
          do: [],
          else: ["strategy #{g.strategy} rings all at once here"]

    attrs = %{
      name: String.slice(g.name, 0, 80),
      number: g.number,
      strategy: @strategies[g.strategy] || "all",
      ring_seconds: (g.ring_seconds || 20) |> max(5) |> min(300),
      # FreePBX's "Ring" is ringing; a music class name plays music instead.
      caller_hears: if(g.ringing in [nil, "", "Ring"], do: "ringing", else: "music"),
      members: members
    }

    create(
      st,
      :ring_group,
      g.number,
      label,
      fn -> Core.create_ring_group(st.scope, attrs, st.actor) end,
      notes
    )
  end

  # An extension of the backup, an outside number (FreePBX's trailing #, or a leading 0 or +),
  # or left out.
  defp member(m, {acc, notes}, st) do
    number = String.trim_trailing(m, "#")
    outside? = String.ends_with?(m, "#") or String.starts_with?(number, ["0", "+"])

    case {st.ids.extension[number], outside? && to_e164(number, st.rule)} do
      {id, _} when id != nil -> {acc ++ [%{type: "extension", extension_id: real(id)}], notes}
      {nil, {:ok, e}} -> {acc ++ [%{type: "external", number: e}], notes}
      {nil, :error} -> {acc, notes ++ ["member #{m} is not a number: left out"]}
      {nil, false} -> {acc, notes ++ ["member #{m} is not an extension in the backup: left out"]}
    end
  end

  ## IVRs

  def ivrs(st) do
    existing = Map.new(Core.list_ivrs(st.scope), &{&1.name, &1})

    Enum.reduce(st.model.ivrs, st, fn i, st ->
      name = String.slice(i.name, 0, 80)

      case existing[name] do
        %{} = ivr -> exists(st, :ivr, i.id, ivr.id, name)
        nil -> ivr(st, i, name)
      end
    end)
  end

  defp ivr(st, i, name) do
    prompt = i.announcement && st.ids.prompt[i.announcement]

    notes =
      if(i.announcement && is_nil(prompt),
        do: ["its greeting is missing: it says nothing until one is chosen"],
        else: []
      ) ++ if(i.options == [], do: ["it has no key options"], else: [])

    attrs = %{
      name: name,
      prompt_id: real(prompt),
      direct_dial: i.direct_dial,
      timeout_seconds: (i.timeout_seconds || 5) |> max(1) |> min(30),
      attempts: (i.attempts || 3) |> max(1) |> min(5)
    }

    create(st, :ivr, i.id, name, fn -> Core.create_ivr(st.scope, attrs, st.actor) end, notes)
  end

  ## Announcements

  def announcements(st) do
    existing = Map.new(Core.list_announcements(st.scope), &{&1.name, &1})

    Enum.reduce(Map.get(st.model, :announcements, []), st, fn a, st ->
      name = String.slice(a.name, 0, 80)

      case existing[name] do
        %{} = found -> exists(st, :announcement, a.id, found.id, name)
        nil -> announcement(st, a, name)
      end
    end)
  end

  defp announcement(st, a, name) do
    case a.recording && st.ids.prompt[a.recording] do
      nil ->
        item(st, :announcement, name, :skipped, ["its recording is not in the backup"])

      prompt ->
        notes = Enum.map(a.unsupported, &"#{&1} is not carried over")
        attrs = %{name: name, prompt_id: real(prompt), skippable: a.skippable}

        create(
          st,
          :announcement,
          a.id,
          name,
          fn -> Core.create_announcement(st.scope, attrs, st.actor) end,
          notes
        )
    end
  end

  ## Time conditions

  def time_conditions(st) do
    existing = Map.new(Core.list_time_conditions(st.scope), &{&1.name, &1})

    st.model.time_conditions
    |> Enum.with_index(1)
    |> Enum.reduce(st, fn {tc, n}, st ->
      name = String.slice(tc.name, 0, 80)

      case existing[name] do
        %{} = t -> exists(st, :time_condition, tc.id, t.id, name)
        nil -> time_condition(st, tc, name, min(n + map_size(existing), 99))
      end
    end)
  end

  defp time_condition(st, tc, name, code) do
    {rules, notes} = rules(tc.times)
    attrs = %{name: name, code: code, rules: rules, use_holidays: false}

    create(
      st,
      :time_condition,
      tc.id,
      name,
      fn -> Core.create_time_condition(st.scope, attrs, st.actor) end,
      notes
    )
  end

  @days %{"mon" => 1, "tue" => 2, "wed" => 3, "thu" => 4, "fri" => 5, "sat" => 6, "sun" => 7}

  @doc false
  def rules(times), do: Enum.reduce(times, {[], []}, &rule/2)

  defp rule(t, {rules, notes}) do
    case String.split(to_string(t), "|") do
      [hours, days | dates] ->
        {from, to} = hours(hours)

        note =
          if Enum.all?(dates, &(&1 in ["*", ""])),
            do: [],
            else: ["dates in #{t} are not carried over"]

        {rules ++ [%{days: days(days), from: from, to: to}], notes ++ note}

      _ ->
        {rules, notes ++ ["time #{t} not understood: left out"]}
    end
  end

  defp hours("*"), do: {"00:00", "23:59"}

  defp hours(h) do
    case String.split(h, "-") do
      [a, b] -> {pad(a), pad(b)}
      [a] -> {pad(a), pad(a)}
    end
  end

  defp pad(t) do
    case String.split(t, ":") do
      [h, m] -> String.pad_leading(h, 2, "0") <> ":" <> String.pad_leading(m, 2, "0")
      _ -> "00:00"
    end
  end

  defp days("*"), do: Enum.to_list(1..7)

  defp days(d) do
    case String.split(d, "-") do
      [a, b] -> span(@days[a] || 1, @days[b] || 7)
      [a] -> [@days[a] || 1]
    end
  end

  # A weekday span, wrapping over the week's end (sun-thu).
  defp span(x, y) when x <= y, do: Enum.to_list(x..y)
  defp span(x, y), do: Enum.to_list(x..7) ++ Enum.to_list(1..y)
end
