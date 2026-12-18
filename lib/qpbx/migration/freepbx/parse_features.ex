defmodule QPBX.Migration.FreePBX.ParseFeatures do
  @moduledoc """
  The rest of the model `QPBX.Migration.FreePBX.Parse` builds, still in FreePBX's terms:

    * `queues`: number, name, strategy, ring and wait seconds, wrap-up, announce frequency,
      static and dynamic (log in) members, music class, join announcement, failover
    * `conferences`: number, name, user and admin PIN; `paging`: number, name, members, duplex
    * `daynight`: each switch (id, name, day and night destinations, feature code `*28<id>`)
    * `misc`: misc destination id => the number it dials
    * `blocked`: numbers of the Blacklist module; `contacts`: Contact Manager's external groups
    * `parking`: the default lot, or nil; `trunks`: names, reported only
    * `routes`: outbound routes (name, emergency, the PINs it asks for (its route password and
      the Pin Sets module's sets on it), its time group's times, patterns with their prefix,
      caller ID and prepended digits)
    * per extension (`extension_states/2`): follow-me on, call forward (always, busy,
      unavailable) and do not disturb
  """
  alias QPBX.Migration.FreePBX.Parse

  def parse(j) do
    %{
      queues: queues(get_in(j, ["Queues", "configs"]) || %{}),
      conferences: conferences(get_in(j, ["Conferences", "configs", "data"]) || []),
      paging: paging(get_in(j, ["Paging", "configs", "data"]) || []),
      daynight: daynight(get_in(j, ["Daynight", "configs", "tables", "daynight"]) || []),
      misc: misc(get_in(j, ["Miscdests", "configs"]) || []),
      blocked: blocked(get_in(j, ["Blacklist", "configs", "data"]) || []),
      contacts: contacts(get_in(j, ["Contactmanager", "configs", "data"]) || []),
      parking: parking(get_in(j, ["Parking", "configs"])),
      trunks: names(get_in(j, ["Core", "configs", "Trunks", "trunks"]), "channelid"),
      routes: routes(j)
    }
  end

  defp routes(j),
    do:
      routes(
        get_in(j, ["Core", "configs", "Routing"]),
        get_in(j, ["Timeconditions", "configs", "tables", "timegroups_details"]) || [],
        get_in(j, ["Pinsets", "configs"]) || %{}
      )

  @doc "Follow-me, call forward and do not disturb of extension `n`."
  def extension_states(j, n) do
    fm = get_in(j, ["Findmefollow", "configs", "fmstatus"]) || []
    cf = get_in(j, ["Callforward", "configs", "data", n, "numbers"]) || %{}
    dnd = get_in(j, ["Donotdisturb", "configs", "astdb"]) || %{}

    %{
      # FreePBX's "ddial" (dial the extension directly) false means follow-me is on.
      follow_me_on: Enum.any?(fm, &(to_string(&1["grpnum"]) == n and &1["ddial"] == false)),
      forward: %{always: number(cf["CF"]), busy: number(cf["CFB"]), no_answer: number(cf["CFU"])},
      dnd: is_map(dnd) and dnd["/DND/#{n}"] == "YES"
    }
  end

  ## Queues

  defp queues(configs) do
    details =
      Enum.group_by(get_in(configs, ["tables", "queues_details"]) || [], &to_string(&1["id"]))

    dynamic = dynamic_members(configs["astdb"] || [])

    for q <- get_in(configs, ["tables", "queues_config"]) || [],
        do: queue(q, details, dynamic)
  end

  defp queue(q, details, dynamic) do
    n = to_string(q["extension"])
    d = details[n] || []
    get = fn k -> Enum.find_value(d, &(&1["keyword"] == k && blank(&1["data"]))) end
    announce? = get.("announce-position") == "yes" or get.("announce-holdtime") == "yes"

    %{
      number: n,
      name: blank(q["descr"]) || "Queue #{n}",
      strategy: get.("strategy"),
      ring_seconds: int(get.("timeout")),
      max_wait_seconds: int(q["maxwait"]),
      wrapup_seconds: int(get.("wrapuptime")),
      announce_seconds: if(announce?, do: int(get.("announce-frequency"))),
      members: for(%{"keyword" => "member", "data" => m} <- d, do: member(m)),
      dynamic: Map.get(dynamic, n, []),
      music: get.("music"),
      join_announcement: q["joinannounce_id"] not in [nil, "", 0, "0", "none"],
      overflow: Parse.dest(q["dest"])
    }
  end

  # `Local/106@from-queue/n,0`
  defp member(m), do: m |> String.split(["/", "@"]) |> Enum.at(1)

  # astdb `QPENALTY` `<queue>/agents/<ext>`: members who log in and out.
  defp dynamic_members(astdb) do
    for %{"QPENALTY" => keys} <- List.wrap(astdb),
        {key, _} <- keys,
        [q, "agents", ext] <- [String.split(key, "/")],
        reduce: %{} do
      acc -> Map.update(acc, q, [ext], &(&1 ++ [ext]))
    end
  end

  ## Conferences and paging

  defp conferences(data) do
    for c <- data do
      %{
        number: to_string(c["exten"]),
        name: blank(c["description"]) || "Conference #{c["exten"]}",
        pin: blank(c["userpin"]),
        admin_pin: blank(c["adminpin"]),
        options: blank(c["options"])
      }
    end
  end

  defp paging(data) do
    for p <- data do
      %{
        number: to_string(p["page_group"]),
        name: blank(p["description"]) || "Paging #{p["page_group"]}",
        members: Enum.map(List.wrap(p["plist"]), &to_string/1),
        duplex: p["duplex"] in [1, "1", true]
      }
    end
  end

  ## Day/night, misc destinations

  defp daynight(rows) do
    rows
    |> Enum.group_by(&to_string(&1["ext"]))
    |> Enum.map(fn {id, rs} ->
      get = fn mode -> Enum.find_value(rs, &(&1["dmode"] == mode && blank(&1["dest"]))) end

      %{
        id: id,
        name: get.("fc_description") || "Day/night #{id}",
        day: Parse.dest(get.("day")),
        night: Parse.dest(get.("night"))
      }
    end)
  end

  defp misc(list),
    do: Map.new(for(m <- List.wrap(list), is_map(m), do: {to_string(m["id"]), m["destdial"]}))

  ## Blocked numbers, contacts, parking

  # The row `number: "dest"` holds where blocked callers go, not a number.
  defp blocked(data) do
    for b <- data, (n = blank(b["number"])) not in [nil, "dest"] do
      %{number: n, description: blank(b["description"])}
    end
  end

  defp contacts(data) do
    for c <- data, c["grouptype"] == "external" do
      %{
        name: blank(c["displayname"]) || blank("#{c["fname"]} #{c["lname"]}") || "Contact",
        company: blank(c["company"]),
        group: blank(c["groupname"]),
        numbers: for(i <- 1..10, n = number(c["phone_#{i}_number"]), do: n)
      }
    end
  end

  # FreePBX 17 nests the lot under "settings"; 16 gives it as it is.
  defp parking(%{"settings" => p}), do: parking(p)
  defp parking(%{"parkext" => _} = p), do: lot(p)
  defp parking(_), do: nil

  defp lot(p) do
    %{
      number: blank(p["parkext"]),
      first_slot: int(p["parkpos"]),
      slots: int(p["numslots"]),
      timeout_seconds: int(p["parkingtime"])
    }
  end

  defp routes(list, time_details, pinsets) do
    times = Enum.group_by(time_details, &to_string(&1["timegroupid"]), & &1["time"])

    for r <- List.wrap(list), is_map(r) do
      group = r["time_group_id"]

      %{
        name: blank(r["name"]) || "Route #{r["route_id"]}",
        emergency: r["emergency_route"] in ["YES", "yes", "1", 1, true],
        pins: route_pins(r, pinsets),
        time_group: group not in [nil, "", 0, "0"],
        times: times[to_string(group)] || [],
        patterns:
          for(
            pt <- List.wrap(r["patterns"]),
            is_map(pt),
            pass = blank(pt["match_pattern_pass"]),
            do: %{
              pass: pass,
              prefix: blank(pt["match_pattern_prefix"]),
              cid: blank(pt["match_cid"]),
              prepend: blank(pt["prepend_digits"])
            }
          )
      }
    end
  end

  # The route's own password (digits; FreePBX also takes a file's path there) and the PINs of
  # every Pin Set used on it.
  defp route_pins(r, pinsets) do
    sets = Map.new(List.wrap(pinsets["listPinsets"]), &{to_string(&1["pinsets_id"]), &1})

    used =
      for u <- List.wrap(pinsets["pinsetUsage"]),
          u["dispname"] == "routing" and to_string(u["foreign_id"]) == to_string(r["route_id"]),
          set = sets[to_string(u["pinsets_id"])],
          pin <- String.split(to_string(set["passwords"]), ~r/\s+/, trim: true),
          do: %{set: blank(set["description"]), pin: pin}

    own = to_string(r["password"])
    if(String.match?(own, ~r/\A\d+\z/), do: [%{set: nil, pin: own}], else: []) ++ used
  end

  defp names(list, key), do: for(t <- List.wrap(list), is_map(t), n = blank(t[key]), do: n)

  defp number(v) when is_binary(v), do: blank(String.trim(v))
  defp number(_), do: nil

  defp blank(v) when v in [nil, ""], do: nil
  defp blank(v), do: v |> to_string() |> String.trim() |> then(&if(&1 == "", do: nil, else: &1))

  defp int(nil), do: nil
  defp int(v) when is_integer(v), do: v

  defp int(v) do
    case Integer.parse(to_string(v)) do
      {n, _} -> n
      :error -> nil
    end
  end
end
