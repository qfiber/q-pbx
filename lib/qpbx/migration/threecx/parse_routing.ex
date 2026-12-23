defmodule QPBX.Migration.ThreeCX.ParseRouting do
  @moduledoc """
  The call routing of a 3CX backup in the import model's terms (`ThreeCX.Parse` calls it):
  ring groups, queues, digital receptionists, numbers, outbound rules and hours.

  In 3CX each ring group, queue and receptionist says where its calls go when its department is
  on holiday, on a break or closed. Here those are time conditions in front of it, in 3CX's
  order (holidays, breaks, hours): "Front desk (800) hours" is open to the group and closed to
  where 3CX sent the call. Whatever pointed at the group points at the first of them. Hours that
  never close make none. Holidays are the company's here, so every department's are added.
  """
  alias QPBX.Migration.ThreeCX.{Parse, Xml}

  @always "ProceedWithNoExceptions"
  @default "__DEFAULT__"

  @ring %{"RingAll" => "ringall", "Hunt" => "hunt"}
  @polling %{
    "RingAll" => "ringall",
    "Hunt" => "rrordered",
    "NextAgent" => "rrmemory",
    "HuntRandomStart" => "random",
    "LongestWaiting" => "leastrecent",
    "FewestAnswered" => "fewestcalls"
  }

  @doc """
  The routing part of the model; `class` gives a queue's music file as its own class or nil,
  `rule` is the company's number format (an outbound rule by length says no more than that).
  """
  def parse(tenant, dns, rule, class) do
    groups = Xml.all(tenant, ["Groups", "Group"])
    dns = Enum.filter(dns, &(Parse.number(&1) =~ ~r/\A\d+\z/ and not system_menu?(&1)))
    lines = for l <- of(dns, "ExternalLine"), not bridge?(l), do: l
    {paging, ringing} = Enum.split_with(of(dns, "RingGroup"), &paging?/1)
    kinds = Map.new(dns, &{Parse.number(&1), kind(&1)})
    ctx = %{kinds: kinds, first: %{}}

    chains =
      Map.new(ringing ++ of(dns, "Queue") ++ of(dns, "IVR"), fn dn ->
        n = Parse.number(dn)
        {n, chain(n, "#{Xml.text(dn, ["Name"])} (#{n})", department(groups, n), routes(dn))}
      end)

    first = for {n, [s | _]} <- chains, into: %{}, do: {n, s.id}
    ctx = %{ctx | first: first}
    dids = Enum.flat_map(lines, &dids(&1, groups, ctx))

    %{
      ring_groups: Enum.map(ringing, &ring_group(&1, ctx)),
      paging: Enum.map(paging, &paging/1),
      queues: Enum.map(of(dns, "Queue"), &queue(&1, ctx, class)),
      ivrs: Enum.map(of(dns, "IVR"), &ivr(&1, ctx)),
      time_conditions:
        Enum.flat_map(Enum.sort(chains), fn {n, segments} ->
          linked(segments, {kinds[n], n}, ctx)
        end) ++ Enum.flat_map(dids, & &1.time_conditions),
      holidays: groups |> Enum.flat_map(&holidays(&1, Date.utc_today())) |> Enum.uniq(),
      dids: Enum.map(dids, &Map.delete(&1, :time_conditions)),
      misc: misc(tenant),
      routes: tenant |> Xml.all(["OutboundRules", "OutboundRule"]) |> Enum.map(&route(&1, rule)),
      trunks: Enum.map(lines, &(Xml.text(&1, ["Gateway"]) || Parse.number(&1)))
    }
  end

  @doc "The number inside the system a destination names."
  def internal(node) do
    case Xml.first(node, ["Internal"]) do
      %{attrs: %{"DN" => n}} -> n
      _ -> nil
    end
  end

  defp of(dns, tag), do: Enum.filter(dns, &(&1.tag == tag))
  defp paging?(dn), do: Xml.text(dn, ["RingStrategy"]) == "Paging"
  defp bridge?(line), do: Parse.props(line)["WEBRTC_ACTIVE_BRIDGE"] == "1"

  # 3CX's own menus (unlocking phones, queue callback) have no keys and no type.
  defp system_menu?(dn) do
    dn.tag == "IVR" and Xml.all(dn, ["Forwards", "IVRForward"]) == [] and
      Parse.props(dn)["IVRTYPE"] == nil
  end

  defp kind(%{tag: "Extension"}), do: :extension
  defp kind(%{tag: "Queue"}), do: :queue
  defp kind(%{tag: "IVR"}), do: :ivr
  defp kind(%{tag: "RingGroup"} = dn), do: if(paging?(dn), do: :paging, else: :ring_group)
  defp kind(_), do: nil

  ## Destinations

  # `<To>` with its number, or a route written `To.number.outside`.
  defp dest(node, ctx),
    do: dest(Xml.text(node, ["To"]), internal(node), Xml.text(node, ["External"]), ctx)

  defp dest(to, _n, _external, _ctx) when to in [nil, "None", "EndCall"], do: :hangup
  defp dest("External", _n, external, _ctx) when is_binary(external), do: {:misc, external}
  defp dest("VoiceMail", n, _external, _ctx) when is_binary(n), do: {:voicemail, n}

  defp dest(to, n, _external, ctx) do
    case ctx.kinds[n] do
      kind when kind in [nil, :paging] -> {:unsupported, String.trim("3CX's #{to} #{n}")}
      kind -> if(id = ctx.first[n], do: {:time_condition, id}, else: {kind, n})
    end
  end

  defp route_dest(route, ctx) do
    [to, n, external] = String.split(route <> "..", ".") |> Enum.take(3)
    dest(to, blank(n), blank(external), ctx)
  end

  # An outside number is its own reference.
  defp misc(node) do
    own = for %{tag: "External", text: n} <- node.nodes, n != "", into: %{}, do: {n, n}

    own =
      for %{tag: t, text: "External." <> rest} <- node.nodes,
          String.ends_with?(t, "Route"),
          n = rest |> String.split(".") |> List.last(),
          n != "",
          into: own,
          do: {n, n}

    Enum.reduce(node.nodes, own, &Map.merge(&2, misc(&1)))
  end

  ## Hours

  defp department(groups, n) do
    Enum.find(groups, fn g ->
      Enum.any?(Xml.all(g, ["Members", "Member"]), &(&1.attrs["DN"] == n))
    end) || default(groups)
  end

  defp default(groups), do: Enum.find(groups, &(Xml.text(&1, ["Name"]) == @default))

  defp routes(dn) do
    for {key, tag} <- [
          holiday: "HolidaysRoute",
          break: "BreakTimeRoute",
          closed: "OutOfOfficeHoursRoute"
        ],
        r = Xml.text(dn, [tag]),
        not String.starts_with?(r, @always),
        into: %{},
        do: {key, {r, Xml.text(dn, [tag <> "PromptEnabled"]) == "True"}}
  end

  # The time conditions in front of a number, first to last (none when nothing applies).
  defp chain(id, name, group, routes) do
    hours = periods(Xml.first(group, ["Hours"]))
    breaks = periods(Xml.first(group, ["BreakTime"]))

    [
      routes[:holiday] && Xml.all(group, ["OfficeHolidays", "OfficeHoliday"]) != [] &&
        %{id: "#{id}-holidays", name: "#{name} holidays", rules: [], route: routes.holiday},
      routes[:break] && breaks != [] &&
        %{id: "#{id}-breaks", name: "#{name} breaks", rules: breaks, route: routes.break},
      routes[:closed] && not always?(hours) &&
        %{id: "#{id}-hours", name: "#{name} hours", rules: hours, route: routes.closed}
    ]
    |> Enum.filter(& &1)
  end

  # Each one's calls that go on reach the next, the last one's what they stand before.
  defp linked(segments, target, ctx) do
    nexts =
      segments |> Enum.drop(1) |> Enum.map(&{:time_condition, &1.id}) |> Enum.concat([target])

    for {s, next} <- Enum.zip(segments, nexts) do
      {route, prompt?} = s.route
      away = route_dest(route, ctx)
      break? = String.ends_with?(s.id, "-breaks")

      %{
        id: s.id,
        name: s.name,
        times: [],
        rules: s.rules,
        holidays: String.ends_with?(s.id, "-holidays"),
        open: if(break?, do: away, else: next),
        closed: if(break?, do: next, else: away),
        notes:
          if(prompt?, do: ["the announcement 3CX played first is not carried over"], else: [])
      }
    end
  end

  @days ~w(Monday Tuesday Wednesday Thursday Friday Saturday Sunday)

  # Days with the same times together, as time condition rules.
  defp periods(hours) do
    for d <- Xml.all(hours, ["PeriodsOfDay"]),
        i = Enum.find_index(@days, &(&1 == d.attrs["DayOfWeek"])),
        p <- Xml.all(d, ["PeriodOfDay"]) do
      {{p.attrs["begin"], String.replace(p.attrs["end"], "24:00", "00:00")}, i + 1}
    end
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.sort()
    |> Enum.map(fn {{from, to}, days} -> %{days: Enum.sort(days), from: from, to: to} end)
  end

  defp always?(rules),
    do: Enum.any?(rules, &(&1.from == "00:00" and &1.to == "00:00" and length(&1.days) == 7))

  # A department's holidays still ahead: one coming every year the next two times.
  defp holidays(group, today) do
    for h <- Xml.all(group, ["OfficeHolidays", "OfficeHoliday"]),
        span <- spans(h, today),
        do: {Xml.text(h, ["Name"]) || "Holiday", span}
  end

  defp spans(h, today) do
    [d1, m1, y1, d2, m2, y2] =
      Enum.map(~w(Day Month Year DayEnd MonthEnd YearEnd), &(Parse.int(Xml.text(h, [&1])) || 0))

    years =
      if Xml.text(h, ["IsRecurrent"]) == "True",
        do:
          for(
            y <- (today.year - 1)..(today.year + 2),
            do: {y, y + if({m2, d2} < {m1, d1}, do: 1, else: 0)}
          ),
        else: [{y1, max(y1, y2)}]

    for(
      {a, b} <- years,
      {:ok, from} <- [Date.new(a, m1, d1)],
      {:ok, to} <- [Date.new(b, m2, d2)],
      Date.compare(to, today) != :lt,
      do: {from, to}
    )
    |> Enum.take(2)
  end

  ## Ring groups, queues, paging

  defp ring_group(dn, ctx) do
    strategy = Xml.text(dn, ["RingStrategy"])

    %{
      number: Parse.number(dn),
      name: Xml.text(dn, ["Name"]) || "Ring group #{Parse.number(dn)}",
      strategy: @ring[strategy] || strategy,
      ringing: nil,
      ring_seconds: Parse.int(Xml.text(dn, ["RingTime"])),
      members: members(dn),
      no_answer: dest(Xml.first(dn, ["Destination"]), ctx)
    }
  end

  defp members(dn), do: for(m <- Xml.all(dn, ["Members", "Member"]), do: m.attrs["DN"])

  defp paging(dn) do
    %{
      number: Parse.number(dn),
      name: Xml.text(dn, ["Name"]) || "Paging #{Parse.number(dn)}",
      members: members(dn),
      duplex: false
    }
  end

  defp queue(dn, ctx, class) do
    props = Parse.props(dn)
    strategy = Xml.text(dn, ["PollingStrategy"])

    out =
      for m <- Xml.all(dn, ["Members", "Member"]),
          m.attrs["QueueStatus"] == "LoggedOut",
          do: m.attrs["DN"]

    %{
      number: Parse.number(dn),
      name: Xml.text(dn, ["Name"]) || "Queue #{Parse.number(dn)}",
      strategy: @polling[strategy] || strategy,
      ring_seconds: Parse.int(Xml.text(dn, ["RingTimeout"])),
      max_wait_seconds: Parse.int(Xml.text(dn, ["MasterTimeout"])),
      wrapup_seconds: Parse.int(props["WRAPUP_TIME"]),
      announce_seconds:
        if(Xml.text(dn, ["AnnounceQueuePosition"]) == "True",
          do: Parse.int(Xml.text(dn, ["AnnouncementInterval"]))
        ),
      members: members(dn),
      dynamic: [],
      music: class.(Xml.text(dn, ["OnHoldFile"])),
      join_announcement: Xml.text(dn, ["EnableIntro"]) == "True",
      overflow: dest(Xml.first(dn, ["Destination"]), ctx),
      notes:
        if(out == [],
          do: [],
          else: ["logged out in 3CX, logged in here: #{Enum.join(out, ", ")}"]
        ) ++
          if(props["CALLBACK_ENABLE_TIME"] in [nil, "-1"],
            do: [],
            else: ["it offered to call back: turn that on for the queue here"]
          )
    }
  end

  ## Digital receptionists

  defp ivr(dn, ctx) do
    props = Parse.props(dn)

    %{
      id: Parse.number(dn),
      name: Xml.text(dn, ["Name"]) || "Menu #{Parse.number(dn)}",
      announcement: Parse.recording(Xml.text(dn, ["PromptFilename"])),
      direct_dial: props["TRANSFER_ENABLE"] == "1",
      timeout_seconds: Parse.int(Xml.text(dn, ["Timeout"])),
      attempts: nil,
      # Repeating the menu is what any key without an option does here.
      options:
        for(
          f <- Xml.all(dn, ["Forwards", "IVRForward"]),
          type = Xml.text(f, ["ForwardType"]),
          type != "RepeatPrompt",
          do: {Xml.text(f, ["Number"]), dest(type, Xml.text(f, ["ForwardDN"]), nil, ctx)}
        ),
      timeout:
        case Xml.text(dn, ["TimeoutForwardType"]) do
          type when type in [nil, "RepeatPrompt"] -> nil
          type -> dest(type, Xml.text(dn, ["TimeoutForwardDN"]), nil, ctx)
        end,
      invalid:
        case props["REDIRECT_UNKNOWN_TO"] do
          nil -> nil
          n -> dest("destination", n, nil, ctx)
        end
    }
  end

  ## Numbers

  # A trunk's numbers: each its own rule's destination, else the trunk's for any number; and one
  # more entry per rule for a caller.
  defp dids(line, groups, ctx) do
    rules = Xml.all(line, ["RoutingRules", "ExternalLineRule"])

    by =
      Enum.group_by(
        rules,
        &(Xml.first(&1, ["Conditions", "Condition"]) || %{attrs: %{}}).attrs["Type"]
      )

    any = by |> Map.get("ForwardAll", []) |> List.first()

    numbers =
      (Xml.text(line, ["DIDNumbers"]) || Xml.text(line, ["ExternalNumber"]) || "")
      |> String.split(",", trim: true)
      |> Enum.map(&String.trim/1)

    for n <- numbers,
        {cid, rule} <-
          [{nil, Enum.find(by["BasedOnDID"] || [], any, &(Xml.text(&1, ["Data"]) == n))}] ++
            for(r <- by["BasedOnCallerID"] || [], do: {Xml.text(r, ["Data"]), r}) do
      did(n, cid, rule && Xml.first(rule, ["ForwardDestinations"]), default(groups), ctx)
    end
  end

  defp did(n, cid, to, office, ctx) do
    main = dest(Xml.first(to, ["OfficeHoursDestination"]), ctx)

    routes =
      for {key, flag, tag} <- [
            {:closed, "AlterDestinationDuringOutOfOfficeHours", "OutOfOfficeHoursDestination"},
            {:holiday, "AlterDestinationDuringHolidays", "HolidaysDestination"}
          ],
          Xml.text(to, [flag]) == "True",
          other = Xml.first(to, [tag]),
          dest(other, ctx) != main,
          into: %{},
          do: {key, {written(other), false}}

    id = Enum.join(["did", n, cid], "-") |> String.trim_trailing("-")
    segments = chain(id, String.trim("#{n} #{cid}"), office, routes)

    %{
      number: n,
      cid: cid,
      destination: if(segments == [], do: main, else: {:time_condition, hd(segments).id}),
      description: nil,
      music: nil,
      time_conditions: linked(segments, main, ctx)
    }
  end

  # A destination as the route text the hours take.
  defp written(node),
    do: Enum.join([Xml.text(node, ["To"]), internal(node), Xml.text(node, ["External"])], ".")

  ## Outbound rules

  # A rule's prefixes and lengths (of all that is dialled) as dial patterns, the digits its first
  # trunk strips as their prefix.
  defp route(rule, format) do
    via =
      Enum.find(Xml.all(rule, ["OutboundRoutes", "OutboundRoute"]), &Xml.text(&1, ["Gateway"]))

    strip = Parse.int(Xml.text(via, ["StripDigits"])) || 0
    prefixes = list(Xml.text(rule, ["Prefix"])) |> then(&if(&1 == [], do: [""], else: &1))
    lengths = rule |> Xml.text(["NumberLengthRanges"]) |> list() |> Enum.flat_map(&range/1)

    limited =
      (Xml.all(rule, ["DNGroups"]) ++ Xml.all(rule, ["DNRanges"])) |> Enum.any?(&(&1.nodes != []))

    {ok, long} = Enum.split_with(prefixes, &(strip <= String.length(&1)))

    %{
      name: Xml.text(rule, ["Name"]) || "Rule",
      emergency: false,
      pins: [],
      time_group: false,
      times: [],
      patterns:
        if(via,
          do:
            for(
              p <- ok,
              {off, kept} = String.split_at(p, strip),
              pass <- numbers(kept, rest(lengths, String.length(p)), format),
              do: %{
                pass: pass,
                prefix: blank(off),
                cid: nil,
                prepend: Xml.text(via, ["Prepend"])
              }
            ),
          else: []
        ),
      notes:
        if(via, do: [], else: ["it has no trunk: the numbers it blocks are blocked here too"]) ++
          if(limited, do: ["it was for some extensions only: here for everyone"], else: []) ++
          if(long == [], do: [], else: ["it strips more digits than its prefix: left out"])
    }
  end

  # What is left after the prefix, by the number format: numbers at home, and abroad when long
  # enough to be one (nine digits after the international prefix).
  defp numbers("", rests, %{country_code: cc} = format) when is_binary(cc) do
    abroad = hd(format.international_prefixes)

    Enum.flat_map(rests, fn rest ->
      n = String.length(rest)

      if(rest == "X." or n - String.length(abroad) >= 9,
        do: [home(rest, n, format), abroad <> cut(rest, abroad)],
        else: [home(rest, n, format)]
      )
    end)
  end

  defp numbers(kept, rests, _format), do: Enum.map(rests, &(kept <> &1))

  # North America's ten digits are written without its 1.
  defp home(rest, 10, %{country_code: "1"}), do: "+1" <> rest

  defp home(rest, _n, %{national_prefix: p} = f) when p in [nil, ""],
    do: "+#{f.country_code}#{rest}"

  defp home(rest, _n, %{national_prefix: p}), do: p <> cut(rest, p)

  defp cut("X.", _prefix), do: "X."
  defp cut(rest, prefix), do: String.slice(rest, String.length(prefix)..-1//1)

  defp rest([], _taken), do: ["X."]

  defp rest(lengths, taken),
    do: for(n <- lengths, n > taken, do: String.duplicate("X", n - taken))

  defp list(nil), do: []
  defp list(text), do: text |> String.split(",", trim: true) |> Enum.map(&String.trim/1)

  defp range(text) do
    case text |> String.split("-") |> Enum.map(&Parse.int/1) do
      [a] when a in 1..30 -> [a]
      [a, b] when a in 1..30 and b in a..30//1 -> Enum.to_list(a..b)
      _ -> []
    end
  end

  defp blank(""), do: nil
  defp blank(text), do: text
end
