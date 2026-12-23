defmodule QPBX.Migration.Import.Routing do
  @moduledoc """
  Import steps (`QPBX.Migration.Import`): ring groups, IVRs, announcements and time
  conditions,
  without their destinations (`Import.Wiring` sets those once every record exists). Ring group
  strategies: `ringall` all at once, `hunt` and `memoryhunt` one after another, `random` round
  robin, others all at once (noted). Time conditions take Asterisk's `times|weekdays|monthdays|months`:
  hours and weekdays; dates beside them are noted, not carried over. A time condition whose times
  are only dates (a holiday list) becomes the company's holidays (the next two of each, FreePBX
  repeats them yearly) and a time condition open except on holidays: open goes where FreePBX
  went outside the dates, closed where it went on them. A day/night switch becomes a time
  condition always open, closed by its feature code (night); the report gives the code it had
  (`code_was`, FreePBX's `*28<id>` when the model has none). A time condition's own `notes`
  (what its source could not express) are added to its report line. A source with exact values
  gives `rules` instead of `times` (or `holidays: true`), and the model's `holidays` as
  `{name, {first, last day}}` (3CX).
  """
  import QPBX.Migration.Import,
    only: [
      create: 6,
      exists: 5,
      item: 5,
      item: 6,
      num: 2,
      real: 1,
      renumbered: 2,
      to_e164: 2,
      errors: 1
    ]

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

      case existing[num(st, g.number)] do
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

    notes = notes ++ renumbered(st, g.number)

    attrs = %{
      name: String.slice(g.name, 0, 80),
      number: num(st, g.number),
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

  @doc """
  The model's time conditions as Q-PBX makes them: holiday lists turned around (open outside
  the dates) and day/night switches added (`id` `"dn<id>"`, open by day, closed at night), so
  `Import.Wiring` sets their destinations like any other.
  """
  def prepare(model) do
    tcs =
      Enum.map(model.time_conditions, fn tc ->
        if holidays?(tc.times),
          do: %{tc | open: tc.closed, closed: tc.open} |> Map.put(:holidays, true),
          else: tc
      end)

    switches =
      for dn <- Map.get(model, :daynight, []),
          do: %{
            id: "dn" <> dn.id,
            name: dn.name,
            times: [],
            open: dn.day,
            closed: dn.night,
            switch: true,
            code_was: Map.get(dn, :code_was) || "*28" <> dn.id
          }

    %{model | time_conditions: tcs ++ switches}
  end

  def time_conditions(st) do
    existing = Map.new(Core.list_time_conditions(st.scope), &{&1.name, &1})
    st = holidays(st)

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

  # Every day, all day (a span from midnight to midnight wraps over the whole day).
  @always [%{days: Enum.to_list(1..7), from: "00:00", to: "00:00"}]

  defp time_condition(st, tc, name, code) do
    {rules, notes, holidays?} =
      cond do
        tc[:switch] -> {@always, [switch_note(tc, code)], false}
        tc[:holidays] -> {@always, ["open except on the company's holidays"], true}
        tc[:rules] -> {tc.rules, [], false}
        true -> rules(tc.times) |> then(fn {r, n} -> {r, n, false} end)
      end

    notes = notes ++ Map.get(tc, :notes, [])

    attrs = %{name: name, code: code, rules: rules, use_holidays: holidays?}

    create(
      st,
      :time_condition,
      tc.id,
      name,
      fn -> Core.create_time_condition(st.scope, attrs, st.actor) end,
      notes
    )
  end

  # Ours are *28<n> from 1 (FreePBX's *28<id> from 0; FusionPBX's call flows their own code).
  defp switch_note(tc, code),
    do: "day/night: *28#{code} switches it to night (it was #{tc.code_was})"

  ## Holidays

  @months ~w(jan feb mar apr may jun jul aug sep oct nov dec)

  # Times that are all dates (no hours, no weekdays): a holiday list.
  defp holidays?([]), do: false

  defp holidays?(times) do
    Enum.all?(times, fn t ->
      match?(
        [h, d, _, _ | _] when h in ["*", ""] and d in ["*", ""],
        String.split(to_string(t), "|")
      )
    end)
  end

  defp holidays(st) do
    existing = MapSet.new(Core.list_holidays(st.scope), &{&1.starts_on, &1.ends_on})
    today = Date.utc_today()

    st =
      Enum.reduce(Map.get(st.model, :holidays, []), st, fn {name, span}, st ->
        holiday(st, name, span, existing)
      end)

    for tc <- st.model.time_conditions, tc[:holidays], t <- tc.times, reduce: st do
      st ->
        case dates(t, today) do
          [] ->
            item(st, :holiday, "#{tc.name}: #{t}", :skipped, ["date not understood"])

          spans ->
            Enum.reduce(spans, st, &holiday(&2, tc.name, &1, existing))
        end
    end
  end

  defp holiday(st, name, {from, to}, existing) do
    label =
      "#{name}: #{Date.to_iso8601(from)}" <>
        if(to == from, do: "", else: " to #{Date.to_iso8601(to)}")

    attrs = %{name: String.slice(name, 0, 80), starts_on: from, ends_on: to}

    cond do
      MapSet.member?(existing, {from, to}) -> item(st, :holiday, label, :exists, [])
      not st.apply -> item(st, :holiday, label, :new, [])
      true -> holiday_create(st, label, attrs)
    end
  end

  defp holiday_create(st, label, attrs) do
    case Core.create_holiday(st.scope, attrs, st.actor) do
      {:ok, h} -> item(st, :holiday, label, :new, [], h.id)
      {:error, reason} -> item(st, :holiday, label, :skipped, [errors(reason)])
    end
  end

  @doc false
  # `*|*|25|dec` or `*|*|10-12|apr` (or a whole month: `*|*|*|aug`): the next two times it comes
  # (this year's when still ahead, and the year after), as {first, last} days.
  def dates(t, today) do
    with [_, _, mdays, month | _] <- String.split(to_string(t), "|"),
         m when is_integer(m) <- Enum.find_index(@months, &(&1 == String.downcase(month))),
         {:ok, {a, b}} <- mdays(mdays) do
      year = if after?(today, m + 1, b), do: today.year + 1, else: today.year

      for y <- [year, year + 1],
          {:ok, from} <- [Date.new(y, m + 1, min(a, Calendar.ISO.days_in_month(y, m + 1)))],
          {:ok, to} <- [Date.new(y, m + 1, min(b, Calendar.ISO.days_in_month(y, m + 1)))],
          do: {from, to}
    else
      _ -> []
    end
  end

  defp mdays(d) when d in ["*", ""], do: {:ok, {1, 31}}

  defp mdays(d) do
    case Enum.map(String.split(d, "-"), &Integer.parse/1) do
      [{a, ""}] when a in 1..31 -> {:ok, {a, a}}
      [{a, ""}, {b, ""}] when a in 1..31 and b in a..31//1 -> {:ok, {a, b}}
      _ -> :error
    end
  end

  # Whether this year's dates are already over.
  defp after?(today, month, last_day),
    do:
      {today.month, today.day} >
        {month, min(last_day, Calendar.ISO.days_in_month(today.year, month))}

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
