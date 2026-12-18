defmodule QPBX.Migration.FusionPBX.ParseRouting do
  @moduledoc """
  The call routing of a FusionPBX export in the import model's terms (`FusionPBX.Parse` calls
  it): ring groups, IVR menus, time conditions and call flows (as day/night switches).

  A FusionPBX time condition is a dialplan whose condition groups are tried in order, each with
  its destination, and a last group without times as the fallback. Groups of dates only (`mon`,
  `mday`) are holidays; groups with `wday`, `minute-of-day`, `time-of-day` or `hour` are hours.
  Neighbouring groups with the same kind and destination are one time condition; each next one
  is the previous one's "closed" destination, ending with the fallback, so a call meets them in
  FusionPBX's order. Times are given as FreePBX writes them (`08:00-17:00|sun-thu|*|*`,
  `*|*|25|dec`), which the import already reads. FreeSWITCH counts weekdays from Sunday (1) and
  minutes of the day from 1.
  """
  alias QPBX.Migration.FusionPBX.Dest

  # FusionPBX's strategies by FreePBX's names (which the import maps).
  @strategies %{
    "simultaneous" => "ringall",
    "enterprise" => "ringall",
    "sequence" => "hunt",
    "rollover" => "hunt",
    "random" => "random"
  }

  def ring_groups(rows, idx) do
    members = Enum.group_by(rows.("v_ring_group_destinations"), & &1["ring_group_uuid"])

    for g <- rows.("v_ring_groups") do
      %{
        number: g["ring_group_extension"],
        name: blank(g["ring_group_name"]) || "Ring group #{g["ring_group_extension"]}",
        strategy: @strategies[g["ring_group_strategy"]] || g["ring_group_strategy"],
        ringing: nil,
        ring_seconds: g["ring_group_call_timeout"],
        members:
          for(
            m <-
              Enum.sort_by(members[g["ring_group_uuid"]] || [], &(&1["destination_delay"] || 0)),
            m["destination_enabled"] != false,
            n = blank(m["destination_number"]),
            do: n
          ),
        no_answer: Dest.action(g["ring_group_timeout_app"], g["ring_group_timeout_data"], idx)
      }
    end
  end

  # FusionPBX's exit (after the timeouts or wrong keys) is both destinations here.
  def ivrs(rows, idx) do
    options = Enum.group_by(rows.("v_ivr_menu_options"), & &1["ivr_menu_uuid"])

    for i <- rows.("v_ivr_menus") do
      exit = Dest.action(i["ivr_menu_exit_app"], i["ivr_menu_exit_data"], idx)

      %{
        id: i["ivr_menu_extension"],
        name: blank(i["ivr_menu_name"]) || "IVR #{i["ivr_menu_extension"]}",
        announcement: greeting(i["ivr_menu_greet_long"]),
        direct_dial: i["ivr_menu_direct_dial"] == true,
        timeout_seconds: div(i["ivr_menu_timeout"] || 5000, 1000),
        attempts: i["ivr_menu_max_failures"],
        options:
          for(
            o <-
              Enum.sort_by(options[i["ivr_menu_uuid"]] || [], &(&1["ivr_menu_option_order"] || 0)),
            o["ivr_menu_option_enabled"] != false,
            do: {o["ivr_menu_option_digits"], option(o, idx)}
          ),
        timeout: exit,
        invalid: exit
      }
    end
  end

  # A greeting is a recording's file name (a path or a sound of FreeSWITCH's own: its last part).
  defp greeting(nil), do: nil
  defp greeting(g), do: g |> String.split("/") |> List.last() |> blank()

  defp option(%{"ivr_menu_option_action" => "menu-exec-app", "ivr_menu_option_param" => p}, idx) do
    case String.split(to_string(p), " ", parts: 2) do
      [app, data] -> Dest.action(app, data, idx)
      [app] -> Dest.action(app, "", idx)
    end
  end

  defp option(o, _idx),
    do:
      {:unsupported, String.trim("#{o["ivr_menu_option_action"]} #{o["ivr_menu_option_param"]}")}

  def daynight(rows, idx) do
    for f <- rows.("v_call_flows") do
      %{
        id: f["call_flow_extension"],
        name: blank(f["call_flow_name"]) || "Call flow #{f["call_flow_extension"]}",
        day: Dest.action(f["call_flow_app"], f["call_flow_data"], idx),
        night: Dest.action(f["call_flow_alternate_app"], f["call_flow_alternate_data"], idx),
        code_was: blank(f["call_flow_feature_code"])
      }
    end
  end

  ## Outside-line prefix

  # The Outbound Routes app's id in `v_dialplans`.
  @outbound "8c914ec3-9fc0-8ab5-4cda-6c9288bdc9a3"

  @doc """
  The outbound routes (#88) in the model's terms: name; patterns read from each route's
  `destination_number` expression (`^9(0\\d{8,9})$` gives 0XXXXXXXX and 0XXXXXXXXX, with
  prefix 9); digits its bridge puts before the number (`.../gateway/<id>/1010$1`); the PIN it
  asks for (`pin_number`). Expressions this cannot read are left in `left`, by
  `routes_left/1`.
  """
  def outbound_routes(rows) do
    for {d, ds} <- outbound(rows), {:ok, patterns} <- [route_patterns(ds)] do
      pin =
        Enum.find_value(
          ds,
          &(&1["dialplan_detail_type"] == "set" && pin_number(&1["dialplan_detail_data"]))
        )

      %{
        name: blank(d["dialplan_name"]) || "Route #{d["dialplan_number"]}",
        emergency: false,
        pins: if(pin, do: [%{set: nil, pin: pin}], else: []),
        time_group: false,
        times: [],
        patterns:
          for(
            {prefix, pass} <- patterns,
            do: %{pass: pass, prefix: prefix, cid: nil, prepend: prepend(ds)}
          )
      }
    end
  end

  @doc "Outbound routes whose expression `outbound_routes/1` cannot read, for the report."
  def routes_left(rows) do
    for {d, ds} <- outbound(rows),
        route_patterns(ds) == :error,
        do:
          {:route, blank(d["dialplan_name"]) || "Route",
           "its number pattern is not one this server reads"}
  end

  # The enabled outbound routes that bridge somewhere, each with its details.
  defp outbound(rows) do
    details = Enum.group_by(rows.("v_dialplan_details"), & &1["dialplan_uuid"])

    for d <- rows.("v_dialplans"),
        d["app_uuid"] == @outbound and d["dialplan_enabled"] != false,
        ds = details[d["dialplan_uuid"]] || [],
        Enum.any?(ds, &(&1["dialplan_detail_type"] == "bridge")),
        do: {d, ds}
  end

  defp route_patterns(ds) do
    exprs =
      for x <- ds,
          x["dialplan_detail_tag"] == "condition" and
            x["dialplan_detail_type"] == "destination_number",
          do: to_string(x["dialplan_detail_data"])

    parsed = Enum.map(exprs, &expression/1)
    if exprs != [] and :error not in parsed, do: {:ok, Enum.concat(parsed)}, else: :error
  end

  # `^<prefix>(<number>)$` as `[{prefix | nil, dial pattern}]`.
  defp expression(expr) do
    with [_, prefix, body] <- Regex.run(~r/\A\^(?:\\\+\?)?(\d{0,2})\((.+)\)\$?\z/, expr),
         {:ok, passes} <- tokens(body, [""]) do
      for p <- passes, do: {blank(prefix), p}
    else
      _ -> :error
    end
  end

  # Regex pieces as dial pattern text; `{n,m}` makes one pattern per length (four at most).
  defp tokens("", acc), do: {:ok, acc}

  defp tokens(rest, acc) do
    case Regex.run(
           ~r/\A(?:(\d)|\\d\{(\d+)(?:,(\d+))?\}|\\d(\+|\*)?|(\[[0-9\-]+\])|(\.\*|\.\+))/,
           rest
         ) do
      [m, d] when d != "" -> tokens(cut(rest, m), add(acc, [d]))
      [m, "", n] -> tokens(cut(rest, m), add(acc, [String.duplicate("X", String.to_integer(n))]))
      [m, "", n, k] -> lengths(rest, m, acc, String.to_integer(n), String.to_integer(k))
      [m, "", "", "", open] when open in ["+", "*"] -> tokens(cut(rest, m), add(acc, ["."]))
      [m, "", "", "", ""] -> tokens(cut(rest, m), add(acc, ["X"]))
      [m, "", "", "", "", class] -> tokens(cut(rest, m), add(acc, [class]))
      [m, "", "", "", "", "", _any] -> tokens(cut(rest, m), add(acc, ["."]))
      _ -> :error
    end
  end

  defp lengths(rest, m, acc, n, k) when k >= n and k - n < 4,
    do: tokens(cut(rest, m), add(acc, for(i <- n..k, do: String.duplicate("X", i))))

  defp lengths(_rest, _m, _acc, _n, _k), do: :error

  defp cut(rest, m), do: binary_part(rest, byte_size(m), byte_size(rest) - byte_size(m))
  defp add(acc, pieces), do: for(a <- acc, p <- pieces, do: a <> p)

  defp pin_number("pin_number=" <> pin), do: if(String.match?(pin, ~r/\A\d+\z/), do: pin)
  defp pin_number(_), do: nil

  # Digits the bridge puts before the number (`.../<digits>$1`).
  defp prepend(ds) do
    Enum.find_value(ds, fn x ->
      x["dialplan_detail_type"] == "bridge" &&
        case Regex.run(~r/\/(\d+)\$1\z/, to_string(x["dialplan_detail_data"])) do
          [_, digits] -> digits
          nil -> nil
        end
    end)
  end

  @doc """
  The digits phones dial before an outside number (#87): the one literal prefix before the
  number's group in every outbound route that bridges somewhere (`^9(0\\d{8,9})$` gives "9"),
  leaving out routes to one fixed number (emergency); nil when none or they differ.
  """
  def outside_prefix(rows) do
    details = Enum.group_by(rows.("v_dialplan_details"), & &1["dialplan_uuid"])

    prefixes =
      for d <- rows.("v_dialplans"),
          d["app_uuid"] == @outbound and d["dialplan_enabled"] != false,
          ds = details[d["dialplan_uuid"]] || [],
          Enum.any?(ds, &(&1["dialplan_detail_type"] == "bridge")),
          x <- ds,
          x["dialplan_detail_tag"] == "condition" and
            x["dialplan_detail_type"] == "destination_number",
          expr = to_string(x["dialplan_detail_data"]),
          not Regex.match?(~r/\A\^\(?\d+\)?\$\z/, expr),
          do: with([_, p] <- Regex.run(~r/\A\^([1-9]\d?)\(/, expr), do: p)

    case Enum.uniq(prefixes) do
      [p] when is_binary(p) -> p
      _ -> nil
    end
  end

  ## Time conditions

  def time_conditions(rows, idx) do
    details = Enum.group_by(rows.("v_dialplan_details"), & &1["dialplan_uuid"])

    for d <- rows.("v_dialplans"),
        d["app_uuid"] == Dest.time_conditions_app(),
        tc <- chain(d, details[d["dialplan_uuid"]] || [], idx),
        do: tc
  end

  defp chain(d, details, idx) do
    groups =
      details
      |> Enum.group_by(&(&1["dialplan_detail_group"] || 0))
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.map(fn {_, rows} ->
        group(Enum.sort_by(rows, &(&1["dialplan_detail_order"] || 0)), idx)
      end)
      |> Enum.reject(&is_nil(&1.dest))

    {timed, rest} = Enum.split_with(groups, &(&1.kind != :fallback))
    fallback = Enum.find_value(rest, & &1.dest)

    n = d["dialplan_number"]
    linked(segments(timed), n, blank(d["dialplan_name"]) || "Time condition #{n}", fallback)
  end

  # Neighbouring groups with the same kind and destination as one.
  defp segments(timed) do
    timed
    |> Enum.chunk_by(&{&1.kind, &1.dest})
    |> Enum.map(fn [g | _] = gs ->
      %{dest: g.dest, times: Enum.flat_map(gs, & &1.times), notes: Enum.flat_map(gs, & &1.notes)}
    end)
  end

  defp linked([], n, name, fallback) do
    [
      %{
        id: n,
        name: name,
        times: ["*|*|*|*"],
        open: fallback,
        closed: fallback,
        notes: ["it has no times: always open"]
      }
    ]
  end

  # Each one's closed destination is the next one; the last one's the fallback.
  defp linked(segments, n, name, fallback) do
    ids = for i <- 1..length(segments), do: if(i == 1, do: n, else: "#{n}-#{i}")

    for {{s, id}, i} <- Enum.with_index(Enum.zip(segments, ids)) do
      next = Enum.at(ids, i + 1)

      %{
        id: id,
        name: if(i == 0, do: name, else: "#{name} (#{i + 1})"),
        times: s.times,
        open: s.dest,
        closed: if(next, do: {:time_condition, next}, else: fallback),
        notes: s.notes
      }
    end
  end

  @hours ~w(wday minute-of-day time-of-day hour)
  @dates ~w(mon mday)

  defp group(rows, idx) do
    conds =
      for r <- rows,
          r["dialplan_detail_tag"] == "condition",
          r["dialplan_detail_type"] != "destination_number",
          into: %{},
          do: {r["dialplan_detail_type"], to_string(r["dialplan_detail_data"])}

    dest =
      Enum.find_value(
        rows,
        &((&1["dialplan_detail_tag"] == "action" and &1["dialplan_detail_type"] != "set") &&
            Dest.action(&1["dialplan_detail_type"], &1["dialplan_detail_data"], idx))
      )

    other = Map.drop(conds, @hours ++ @dates)
    notes = for {k, v} <- other, do: "the condition #{k}=#{v} is not carried over"

    cond do
      Enum.any?(@hours, &Map.has_key?(conds, &1)) ->
        %{kind: :hours, dest: dest, times: [time(conds)], notes: notes}

      Enum.any?(@dates, &Map.has_key?(conds, &1)) ->
        %{kind: :dates, dest: dest, times: dates(conds), notes: notes}

      other != %{} ->
        %{kind: :hours, dest: dest, times: [], notes: notes}

      true ->
        %{kind: :fallback, dest: dest, times: [], notes: []}
    end
  end

  @months ~w(jan feb mar apr may jun jul aug sep oct nov dec)
  @wdays ~w(sun mon tue wed thu fri sat)

  # `hours|weekdays|monthdays|months`, as FreePBX writes them.
  defp time(c) do
    Enum.join([hours(c), span(c["wday"], @wdays), c["mday"] || "*", span(c["mon"], @months)], "|")
  end

  # One `*|*|days|month` a month (a span of months is each of them).
  defp dates(c) do
    for m <- months(c["mon"]), do: "*|*|#{c["mday"] || "*"}|#{m}"
  end

  defp months(nil), do: ["*"]

  defp months(spec) do
    case range(spec) do
      {a, b} when a in 1..12 and b in a..12//1 -> Enum.map(a..b, &Enum.at(@months, &1 - 1))
      _ -> ["*"]
    end
  end

  defp hours(%{"minute-of-day" => m}) do
    case range(m) do
      {a, b} -> clock(a - 1) <> "-" <> clock(b)
      _ -> "*"
    end
  end

  defp hours(%{"time-of-day" => t}) do
    case String.split(t, "-") do
      [a, b] -> String.slice(a, 0, 5) <> "-" <> String.slice(b, 0, 5)
      _ -> "*"
    end
  end

  defp hours(%{"hour" => h}) do
    case range(h) do
      {a, b} -> clock(a * 60) <> "-" <> clock((b + 1) * 60 - 1)
      _ -> "*"
    end
  end

  defp hours(_), do: "*"

  defp clock(m) when m >= 1440, do: "23:59"
  defp clock(m), do: :io_lib.format("~2..0B:~2..0B", [div(m, 60), rem(m, 60)]) |> to_string()

  defp span(nil, _names), do: "*"

  defp span(spec, names) do
    case range(spec) do
      {a, a} -> Enum.at(names, a - 1, "*")
      {a, b} -> "#{Enum.at(names, a - 1)}-#{Enum.at(names, b - 1)}"
      _ -> "*"
    end
  end

  defp range(spec) do
    case Enum.map(String.split(spec, "-"), &Integer.parse/1) do
      [{a, ""}] -> {a, a}
      [{a, ""}, {b, ""}] -> {a, b}
      _ -> nil
    end
  end

  defp blank(v) when v in [nil, ""], do: nil
  defp blank(v), do: v
end
