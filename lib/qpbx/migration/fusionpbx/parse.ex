defmodule QPBX.Migration.FusionPBX.Parse do
  @moduledoc """
  Turns a FusionPBX export (`QPBX.Migration.FusionPBX.Export`) into the model the import steps
  read (`QPBX.Migration.Import`; its keys as `QPBX.Migration.FreePBX.Parse` documents them),
  `source` "FusionPBX":

    * `extensions`: number, name, SIP password, outbound caller ID, ring time, voicemail on or
      off, follow-me (its numbers and whether it is on), forwards (always, busy, no answer), do
      not disturb, and `phones`: the provisioned devices with a line on it (MAC, model, busy-lamp
      keys; `notes` for keys it cannot carry)
    * `mailboxes`: box => pin, name, email, attach; `greetings`: the active greeting of each box
      as its "unavailable" greeting
    * `dids`: each number with its destination, and one more per caller ID condition
    * `contacts`: the phonebook (organization or name, numbers)
    * `recordings`, `music`: as read (`music`: category => tracks)

  Destinations: `{:extension, n}`, `{:voicemail, n}`, `:hangup`, or `{:unsupported, text}` for
  what this version does not carry yet. The rest of the model is empty.
  """

  def parse(export) do
    t = export.tables
    rows = fn name -> Map.get(t, name, []) end
    numbers = MapSet.new(rows.("v_extensions"), & &1["extension"])
    later = later(rows)
    known = Map.new(later, &{&1.number, "the #{&1.what} #{&1.name}"})

    %{
      source: "FusionPBX",
      extensions: extensions(rows),
      mailboxes: mailboxes(rows.("v_voicemails"), rows.("v_extensions")),
      greetings: greetings(rows.("v_voicemails"), export.greetings),
      dids: Enum.flat_map(rows.("v_destinations"), &dids(&1, {numbers, known})),
      contacts: contacts(rows.("v_contacts"), rows.("v_contact_phones")),
      recordings: export.recordings,
      music: music(export.music),
      ring_groups: [],
      ivrs: [],
      announcements: [],
      time_conditions: [],
      queues: [],
      conferences: [],
      paging: [],
      daynight: [],
      misc: [],
      blocked: blocked(rows.("v_call_block")),
      parking: nil,
      trunks: [],
      routes: [],
      left: left(later, rows)
    }
  end

  ## Extensions

  defp extensions(rows) do
    follow = Enum.group_by(rows.("v_follow_me_destinations"), & &1["follow_me_uuid"])
    boxes = Map.new(rows.("v_voicemails"), &{&1["voicemail_id"], &1})
    phones = phones(rows)

    for e <- Enum.sort_by(rows.("v_extensions"), & &1["extension"]) do
      n = e["extension"]

      %{
        number: n,
        name: name(e),
        secret: blank(e["password"]),
        outbound_cid: blank(e["outbound_caller_id_number"]),
        ring_seconds: e["call_timeout"],
        call_waiting: true,
        voicemail: get_in(boxes, [n, "voicemail_enabled"]) == true,
        follow_me: follow_me(follow[e["follow_me_uuid"]], n),
        follow_me_on: e["follow_me_enabled"] == true,
        forward: %{
          always: forward(e, "all"),
          busy: forward(e, "busy"),
          no_answer: forward(e, "no_answer")
        },
        dnd: e["do_not_disturb"] == true,
        phones: Map.get(phones, n, [])
      }
    end
  end

  defp name(e) do
    blank(e["effective_caller_id_name"]) ||
      blank(String.trim("#{e["directory_first_name"]} #{e["directory_last_name"]}")) ||
      blank(e["description"]) || e["extension"]
  end

  defp follow_me(nil, _n), do: []

  defp follow_me(list, n) do
    list
    |> Enum.sort_by(&(&1["follow_me_order"] || 0))
    |> Enum.map(& &1["follow_me_destination"])
    |> Enum.reject(&(&1 in [nil, "", n]))
  end

  defp forward(e, kind) do
    if e["forward_#{kind}_enabled"] == true, do: blank(e["forward_#{kind}_destination"])
  end

  ## Phones

  # extension => the devices with a line registering as it (the first line on each device).
  defp phones(rows) do
    keys = Enum.group_by(rows.("v_device_keys"), & &1["device_uuid"])
    lines = Enum.group_by(rows.("v_device_lines"), & &1["device_uuid"])

    for d <- rows.("v_devices"),
        d["device_enabled"] != false,
        line = first_line(lines[d["device_uuid"]]),
        line != nil,
        reduce: %{} do
      acc ->
        phone = phone(d, keys[d["device_uuid"]] || [])
        Map.update(acc, line["user_id"], [phone], &(&1 ++ [phone]))
    end
  end

  defp first_line(nil), do: nil

  defp first_line(lines) do
    lines
    |> Enum.filter(&(&1["enabled"] != false and blank(&1["user_id"])))
    |> Enum.min_by(&to_string(&1["line_number"]), fn -> nil end)
  end

  defp phone(d, keys) do
    {blf, other} =
      keys
      |> Enum.sort_by(& &1["device_key_id"])
      |> Enum.split_with(&(&1["device_key_type"] == "blf" and blank(&1["device_key_value"])))

    %{
      mac: mac(d["device_address"]),
      model: model(d),
      keys:
        for(
          k <- blf,
          do: %{
            position: k["device_key_id"],
            extension: k["device_key_value"],
            label: blank(k["device_key_label"])
          }
        ),
      notes:
        for(
          k <- other,
          do:
            "key #{k["device_key_id"]} (#{k["device_key_type"]} #{k["device_key_value"]}) is not carried over"
        )
    }
  end

  defp mac(nil), do: nil

  defp mac(address) do
    m = address |> String.downcase() |> String.replace(~r/[^0-9a-f]/, "")
    if String.length(m) == 12, do: m
  end

  # "yealink/t46u" => "Yealink T46U".
  defp model(d) do
    case String.split(to_string(d["device_template"]), "/", parts: 2) do
      [vendor, model] when model != "" -> String.capitalize(vendor) <> " " <> String.upcase(model)
      _ -> blank(d["device_vendor"]) && String.capitalize(d["device_vendor"])
    end
  end

  ## Voicemail

  defp mailboxes(boxes, extensions) do
    names = Map.new(extensions, &{&1["extension"], name(&1)})

    for b <- boxes, into: %{} do
      {b["voicemail_id"],
       %{
         pin: to_string(b["voicemail_password"] || ""),
         name: names[b["voicemail_id"]],
         email: blank(b["voicemail_mail_to"]),
         attach: b["voicemail_file"] == "attach"
       }}
    end
  end

  # FusionPBX plays a box's chosen greeting (`greeting_id`), else its own default.
  defp greetings(boxes, files) do
    for b <- boxes,
        id = b["greeting_id"],
        wav = files[{b["voicemail_id"], to_string(id)}],
        into: %{},
        do: {{b["voicemail_id"], "unavailable"}, wav}
  end

  ## Numbers

  # A number's actions, and one entry more per caller ID condition (as FreePBX's routes by
  # caller, which the import turns into incoming call rules).
  defp dids(%{"destination_type" => "inbound"} = d, ctx) do
    main = %{
      number: d["destination_number"],
      cid: nil,
      destination: d |> Map.get("destination_actions", []) |> List.wrap() |> first_action(ctx),
      description: blank(d["destination_description"]),
      music: nil
    }

    by_caller =
      for c <- List.wrap(d["destination_conditions"]),
          c["condition_field"] == "caller_id_number",
          cid = caller(c["condition_expression"]),
          do: %{
            main
            | cid: cid,
              destination: action(c["condition_app"], c["condition_data"], ctx)
          }

    [main | by_caller]
  end

  defp dids(_other, _ctx), do: []

  defp first_action([a | _], ctx),
    do: action(a["destination_app"], a["destination_data"], ctx)

  defp first_action(_, _ctx), do: nil

  # A caller ID condition written as a plain number (or anchored: ^0521234567$).
  defp caller(nil), do: nil

  defp caller(expr) do
    plain = expr |> String.trim_leading("^") |> String.trim_trailing("$")
    if String.match?(plain, ~r/\A\+?\d+\z/), do: plain
  end

  defp action("transfer", data, {numbers, known}) when is_binary(data) do
    case String.split(data, " ", trim: true) do
      ["*99" <> box | _] ->
        {:voicemail, box}

      [n | _] ->
        cond do
          MapSet.member?(numbers, n) -> {:extension, n}
          known[n] -> {:left, "#{known[n]}, not carried over by this version of the import"}
          true -> {:unsupported, n}
        end

      _ ->
        nil
    end
  end

  defp action("hangup", _data, _ctx), do: :hangup
  defp action(nil, _data, _ctx), do: nil
  defp action(app, data, _ctx), do: {:unsupported, String.trim("#{app} #{data}")}

  ## Not carried over yet

  # Time conditions are dialplans of FusionPBX's Time Conditions app.
  @time_conditions "4b821450-926b-175a-af93-a03c441818b1"

  # What this version leaves for later, with the number it answers on.
  defp later(rows) do
    take = fn table, what, kind, number, name, filter ->
      for r <- rows.(table),
          filter.(r),
          do: %{
            what: what,
            kind: kind,
            number: to_string(r[number] || ""),
            name: "#{r[number]} #{r[name]}" |> String.trim()
          }
    end

    all = fn _ -> true end

    take.(
      "v_ring_groups",
      "ring group",
      :ring_group,
      "ring_group_extension",
      "ring_group_name",
      all
    ) ++
      take.("v_ivr_menus", "IVR", :ivr, "ivr_menu_extension", "ivr_menu_name", all) ++
      take.(
        "v_call_flows",
        "call flow",
        :time_condition,
        "call_flow_extension",
        "call_flow_name",
        all
      ) ++
      take.(
        "v_dialplans",
        "time condition",
        :time_condition,
        "dialplan_number",
        "dialplan_name",
        &(&1["app_uuid"] == @time_conditions)
      ) ++
      take.("v_call_center_queues", "queue", :queue, "queue_extension", "queue_name", all) ++
      take.(
        "v_conference_centers",
        "conference centre",
        :conference,
        "conference_center_extension",
        "conference_center_name",
        all
      ) ++
      take.(
        "v_paging_groups",
        "paging group",
        :paging,
        "paging_group_extension",
        "paging_group_name",
        all
      )
  end

  # Everything in the export the import does not take, each named in the report.
  defp left(later, rows) do
    on_line = MapSet.new(rows.("v_device_lines"), & &1["device_uuid"])

    for(
      l <- later,
      do: {l.kind, l.name, "not carried over by this version of the FusionPBX import"}
    ) ++
      for(
        r <- rows.("v_conference_rooms"),
        do:
          {:conference, "room #{r["conference_room_name"]}",
           "not carried over by this version of the FusionPBX import"}
      ) ++
      for(
        b <- rows.("v_call_block") -- blockable(rows.("v_call_block")),
        do:
          {:blocked, String.trim("#{b["call_block_number"]} #{b["call_block_name"]}"),
           "only incoming calls from a number are blocked here"}
      ) ++
      for(
        r <- rows.("v_recordings"),
        do:
          {:prompt, r["recording_name"] || r["recording_filename"],
           "carried over with the menus that play it, in a later version"}
      ) ++
      for(
        cat <-
          rows.("v_music_on_hold")
          |> Enum.map(& &1["music_on_hold_name"])
          |> Enum.uniq()
          |> Enum.sort()
          |> Enum.drop(1),
        do:
          {:prompt, "hold music #{cat}",
           "one hold music per company here: the first category plays"}
      ) ++
      for(
        d <- rows.("v_devices"),
        not MapSet.member?(on_line, d["device_uuid"]),
        do: {:device, "phone #{d["device_address"]}", "no line on it registers as an extension"}
      ) ++
      for(
        d <- rows.("v_devices"),
        d["device_enabled"] == false,
        do: {:device, "phone #{d["device_address"]}", "switched off in FusionPBX"}
      )
  end

  ## Blocked numbers and hold music

  defp blockable(blocks) do
    Enum.filter(blocks, fn b ->
      b["call_block_enabled"] != false and b["call_block_direction"] in [nil, "inbound"] and
        String.match?(to_string(b["call_block_number"]), ~r/\A\+?\d+\z/)
    end)
  end

  defp blocked(blocks) do
    for b <- blockable(blocks),
        do: %{number: b["call_block_number"], description: blank(b["call_block_name"])}
  end

  # The import's company hold music is the "default" class: the first category takes it.
  defp music(by_category) do
    case Enum.sort(by_category) do
      [] -> %{}
      [{_cat, tracks} | _] -> Map.put(by_category, "default", tracks)
    end
  end

  ## Contacts

  defp contacts(contacts, phones) do
    phones = Enum.group_by(phones, & &1["contact_uuid"])

    for c <- contacts do
      %{
        name:
          blank(c["contact_organization"]) ||
            blank(String.trim("#{c["contact_name_given"]} #{c["contact_name_family"]}")) ||
            "Contact",
        company: blank(c["contact_organization"]),
        group: nil,
        numbers: for(p <- phones[c["contact_uuid"]] || [], n = blank(p["phone_number"]), do: n)
      }
    end
  end

  defp blank(v) when v in [nil, ""], do: nil
  defp blank(v) when is_binary(v), do: if(String.trim(v) == "", do: nil, else: v)
  defp blank(v), do: v
end
