defmodule QPBX.Migration.FreePBX.Parse do
  @moduledoc """
  Turns what `QPBX.Migration.FreePBX.Backup` read into a plain model, still in FreePBX's terms
  (numbers as FreePBX had them, its ids):

    * `extensions`: number, name, secret (PJSIP), outbound caller ID, ring time, call waiting,
      voicemail on or off, follow-me numbers
    * `mailboxes`: number => pin, name, email, attach (`voicemail.conf`, context `default`)
    * `greetings`: {number, kind} => WAV (kinds as Q-PBX names them: unavailable, busy, temporary)
    * `dids`: number, caller ID filter, destination, description
    * `ring_groups`, `ivrs` (with options), `announcements`, `time_conditions` (with their time
      group's rules),
      `recordings` (id => name and WAV)
    * queues, conferences, paging, day/night, misc destinations, blocked numbers, contacts,
      parking, trunks and routes (`QPBX.Migration.FreePBX.ParseFeatures`)

  Destinations become `{:extension, n}`, `{:voicemail, n}`, `{:ring_group, n}`, `{:ivr, id}`,
  `{:announcement, id}`, `{:time_condition, id}` (a day/night switch: `"dn<id>"`), `{:queue, n}`,
  `{:conference, n}`, `{:misc, id}`, `:hangup`, `nil` (none), or `{:unsupported, text}`.
  """
  alias QPBX.Migration.FreePBX.{ParseFeatures, Sql, Unread}

  def parse(b) do
    j = b.json
    core = get_in(j, ["Core", "configs"]) || %{}
    sip = sip_settings(b.devices_sql)

    %{
      extensions: extensions(core, sip, j),
      mailboxes: mailboxes(b.voicemail_conf),
      greetings:
        Map.new(b.greetings, fn {{box, kind}, wav} -> {{box, greeting_kind(kind)}, wav} end),
      dids: dids(core),
      ring_groups: ring_groups(get_in(j, ["Ringgroups", "configs", "groups"]) || []),
      ivrs: ivrs(get_in(j, ["Ivr", "configs"]) || %{}),
      announcements: announcements(get_in(j, ["Announcement", "configs"]) || []),
      time_conditions: time_conditions(get_in(j, ["Timeconditions", "configs", "tables"]) || %{}),
      recordings: recordings(get_in(j, ["Recordings", "configs", "data"]) || [], b.sounds),
      music: Map.get(b, :music, %{})
    }
    |> Map.merge(ParseFeatures.parse(j))
    |> Map.put(:left, Unread.items(j))
  end

  ## Extensions

  # id => %{keyword => value} from the sip table (PJSIP settings, one row per keyword).
  defp sip_settings(sql) do
    sql
    |> Sql.rows("sip")
    |> Enum.reduce(%{}, fn
      [id, key, value | _], acc ->
        Map.update(acc, to_string(id), %{key => value}, &Map.put(&1, key, value))

      _, acc ->
        acc
    end)
  end

  defp extensions(core, sip, j) do
    waiting = get_in(j, ["Callwaiting", "configs", "data"]) || %{}
    follow = get_in(j, ["Findmefollow", "configs", "tables", "findmefollow"]) || []

    for u <- get_in(core, ["Users", "users"]) || [] do
      n = to_string(u["extension"])
      s = sip[n] || %{}

      %{
        number: n,
        name: blank(u["name"]) || n,
        secret: blank(s["secret"]),
        outbound_cid: blank(u["outboundcid"]),
        ring_seconds: int(u["ringtimer"]),
        call_waiting: get_in(waiting, [n, "callwaiting_enable"]) != "DISABLED",
        voicemail: u["voicemail"] not in [nil, "", "novm"],
        follow_me: follow_me(Enum.find(follow, &(to_string(&1["grpnum"]) == n)), n)
      }
      |> Map.merge(ParseFeatures.extension_states(j, n))
    end
  end

  # Outside numbers in the follow-me list (FreePBX marks them with a trailing #).
  defp follow_me(nil, _n), do: []

  defp follow_me(fm, n) do
    fm["grplist"]
    |> to_string()
    |> String.split("-", trim: true)
    |> Enum.reject(&(&1 == n))
    |> Enum.map(&String.trim_trailing(&1, "#"))
  end

  ## Voicemail

  # `[default]` lines: `box => pin,name,email,pager,options` (options `k=v|k=v`).
  defp mailboxes(conf) do
    conf
    |> String.split("\n")
    |> Enum.reduce({nil, %{}}, fn line, {section, acc} ->
      line = line |> String.split(";", parts: 2) |> hd() |> String.trim()

      cond do
        String.match?(line, ~r/\A\[.+\]\z/) ->
          {String.slice(line, 1..-2//1), acc}

        section == "default" and String.contains?(line, "=>") ->
          [box, rest] = String.split(line, "=>", parts: 2)
          # pin,name,email,pager,options (options never hold a comma).
          fields = String.split(String.trim(rest), ",")
          [pin, name, email] = Enum.map(0..2, &(fields |> Enum.at(&1, "") |> String.trim()))
          opts = options(Enum.at(fields, 4, ""))

          {section,
           Map.put(acc, String.trim(box), %{
             pin: pin,
             name: blank(name),
             email: blank(email),
             attach: opts["attach"] != "no"
           })}

        true ->
          {section, acc}
      end
    end)
    |> elem(1)
  end

  defp options(text) do
    for kv <- String.split(text, "|", trim: true),
        [k, v] <- [String.split(kv, "=", parts: 2)],
        into: %{},
        do: {String.trim(k), String.trim(v)}
  end

  defp greeting_kind("unavail"), do: "unavailable"
  defp greeting_kind("busy"), do: "busy"
  defp greeting_kind("temp"), do: "temporary"

  ## Routing

  defp dids(core) do
    for d <- core["Did"] || [] do
      %{
        number: to_string(d["extension"]),
        cid: blank(d["cidnum"]),
        destination: dest(d["destination"]),
        description: blank(d["description"]),
        music: blank(d["mohclass"])
      }
    end
  end

  defp ring_groups(groups) do
    for g <- groups do
      %{
        number: to_string(g["grpnum"]),
        name: blank(g["description"]) || "Ring group #{g["grpnum"]}",
        strategy: g["strategy"],
        ringing: blank(g["ringing"]),
        ring_seconds: int(g["grptime"]),
        members: g["grplist"] |> to_string() |> String.split("-", trim: true),
        no_answer: dest(g["postdest"])
      }
    end
  end

  defp ivrs(configs) do
    # FreePBX 17 keeps each IVR's keys under its id; a flat list is read too.
    entries =
      case configs["entries"] do
        %{} = by_ivr -> by_ivr |> Map.values() |> List.flatten()
        list -> List.wrap(list)
      end

    for {_id, [i | _]} <- configs["ivrs"] || %{} do
      id = to_string(i["id"])

      %{
        id: id,
        name: blank(i["name"]) || "IVR #{id}",
        announcement: recording_ref(i["announcement"]),
        direct_dial: i["directdial"] not in [nil, "", "Disabled"],
        timeout_seconds: int(i["timeout_time"]),
        attempts: int(i["invalid_loops"]),
        options:
          for(
            e <- entries,
            to_string(e["ivr_id"]) == id,
            do: {to_string(e["selection"]), dest(e["dest"])}
          ),
        timeout: dest(i["timeout_destination"]),
        invalid: dest(i["invalid_destination"])
      }
    end
  end

  # FreePBX's "return to IVR", key to repeat and "don't answer" have no equivalent: the import
  # notes them.
  defp announcements(configs) do
    for a <- List.wrap(configs), is_map(a) do
      id = to_string(a["announcement_id"])

      %{
        id: id,
        name: blank(a["description"]) || "Announcement #{id}",
        recording: recording_ref(a["recording_id"]),
        skippable: a["allow_skip"] in [1, "1", true],
        next: dest(a["post_dest"]),
        unsupported:
          Enum.filter(
            [
              {"return to IVR", a["return_ivr"] in [1, "1", true]},
              {"a key to repeat it", blank(a["repeat_msg"]) != nil},
              {"playing without answering", a["noanswer"] in [1, "1", true]}
            ],
            &elem(&1, 1)
          )
          |> Enum.map(&elem(&1, 0))
      }
    end
  end

  defp time_conditions(tables) do
    details = Enum.group_by(tables["timegroups_details"] || [], &to_string(&1["timegroupid"]))

    for tc <- tables["timeconditions"] || [] do
      %{
        id: to_string(tc["timeconditions_id"]),
        name: blank(tc["displayname"]) || "Time condition #{tc["timeconditions_id"]}",
        times: for(d <- details[to_string(tc["time"])] || [], do: d["time"]),
        open: dest(tc["truegoto"]),
        closed: dest(tc["falsegoto"])
      }
    end
  end

  defp recordings(data, sounds) do
    Map.new(data, fn r ->
      {to_string(r["id"]),
       %{name: blank(r["displayname"]) || r["filename"], audio: sounds[r["filename"]]}}
    end)
  end

  defp recording_ref(id) when id in [nil, "", 0, "0", "default"], do: nil
  defp recording_ref(id), do: to_string(id)

  ## Destinations

  @doc "A FreePBX destination (`context,exten,priority`) in the model's terms."
  def dest(nil), do: nil
  def dest(""), do: nil

  # Contexts whose second part is the number or id of what they reach.
  @by_context %{
    "from-did-direct" => :extension,
    "ext-group" => :ring_group,
    "timeconditions" => :time_condition,
    "ext-queues" => :queue,
    "ext-meetme" => :conference,
    "ext-miscdests" => :misc
  }

  def dest(text) do
    case String.split(to_string(text), ",") do
      [context, n | _] when is_map_key(@by_context, context) -> {@by_context[context], n}
      ["ext-local", "vm" <> rest | _] -> {:voicemail, String.replace(rest, ~r/\A[bsiu]/, "")}
      ["ivr-" <> id | _] -> {:ivr, id}
      ["app-announcement-" <> id | _] -> {:announcement, id}
      ["app-daynight", id | _] -> {:time_condition, "dn" <> id}
      ["app-blackhole" | _] -> :hangup
      _ -> {:unsupported, to_string(text)}
    end
  end

  defp blank(v) when v in [nil, ""], do: nil
  defp blank(v), do: to_string(v)

  defp int(v) when is_integer(v), do: v

  defp int(v) when is_binary(v) do
    case Integer.parse(v) do
      {n, _} -> n
      :error -> nil
    end
  end

  defp int(_), do: nil
end
