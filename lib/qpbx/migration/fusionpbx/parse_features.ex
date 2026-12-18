defmodule QPBX.Migration.FusionPBX.ParseFeatures do
  @moduledoc """
  Call center queues, conferences and paging groups of a FusionPBX export in the import model's
  terms (`FusionPBX.Parse` calls it).

  Queues: strategy by FreePBX's names (which the import maps), agents from the tiers (each
  agent's extension from its contact, `user/106@domain`; tier levels noted when there is more
  than one), the agents' ring time and wrap-up, the longest wait, position announcements, the
  hold music category (none when it is the company's), the greeting (noted: no equivalent) and
  the timeout action. Conferences: a conference centre's first room on the centre's number (its
  PINs, waiting for the moderator); more rooms of a centre are reported, as is each plain
  conference (`v_conferences`) on its own number. Paging groups: their members.
  """
  alias QPBX.Migration.FusionPBX.Dest

  @strategies %{
    "ring-all" => "ringall",
    "longest-idle-agent" => "leastrecent",
    "agent-with-fewest-calls" => "fewestcalls",
    "round-robin" => "rrmemory",
    "top-down" => "rrordered",
    "sequentially-by-agent-order" => "rrordered",
    "random" => "random"
  }

  def queues(rows, idx, company_music) do
    agents = Map.new(rows.("v_call_center_agents"), &{&1["call_center_agent_uuid"], &1})
    tiers = Enum.group_by(rows.("v_call_center_tiers"), & &1["call_center_queue_uuid"])

    for q <- rows.("v_call_center_queues"),
        do: queue(q, tiers[q["call_center_queue_uuid"]] || [], agents, idx, company_music)
  end

  defp queue(q, tiers, agents, idx, company_music) do
    mine =
      tiers
      |> Enum.sort_by(&{&1["tier_level"] || 0, &1["tier_position"] || 0})
      |> Enum.flat_map(&List.wrap(agents[&1["call_center_agent_uuid"]]))

    music = music(q["queue_moh_sound"])

    %{
      number: q["queue_extension"],
      name: blank(q["queue_name"]) || "Queue #{q["queue_extension"]}",
      strategy: @strategies[q["queue_strategy"]] || q["queue_strategy"],
      ring_seconds: longest(mine, "agent_call_timeout"),
      max_wait_seconds: q["queue_max_wait_time"],
      wrapup_seconds: longest(mine, "agent_wrap_up_time"),
      announce_seconds: announce(q),
      members: mine |> Enum.map(&agent_extension/1) |> Enum.reject(&is_nil/1),
      dynamic: [],
      music: if(music != company_music, do: music),
      join_announcement: blank(q["queue_greeting"]) != nil,
      overflow: timeout_action(q["queue_timeout_action"], idx),
      notes:
        if(tiers |> Enum.map(& &1["tier_level"]) |> Enum.uniq() |> length() > 1,
          do: ["its agents' tier levels are one level here"],
          else: []
        )
    }
  end

  # The agents' longest time for `field` (one value for the queue here).
  defp longest(agents, field),
    do: agents |> Enum.map(& &1[field]) |> Enum.reject(&is_nil/1) |> Enum.max(fn -> nil end)

  # `local_stream://<domain>/<category>` (or `local_stream://default`): the category.
  defp music(nil), do: nil

  defp music(sound) do
    case String.split(String.replace_prefix(sound, "local_stream://", ""), "/") do
      [_domain, category | _] -> category
      _ -> nil
    end
  end

  defp announce(q) do
    if blank(q["queue_announce_position"]) || blank(q["queue_announce_sound"]),
      do: q["queue_announce_frequency"]
  end

  # `user/106@dental.lab.test`, else the agent's id or name when it is a number.
  defp agent_extension(a) do
    case Regex.run(~r{\Auser/([^@]+)@}, to_string(a["agent_contact"])) do
      [_, n] -> n
      _ -> Enum.find([a["agent_id"], a["agent_name"]], &(is_binary(&1) and &1 =~ ~r/\A\d+\z/))
    end
  end

  # `transfer:*99105 XML dental`.
  defp timeout_action(nil, _idx), do: nil

  defp timeout_action(action, idx) do
    case String.split(action, ":", parts: 2) do
      [app, data] -> Dest.action(app, data, idx)
      [app] -> Dest.action(app, "", idx)
    end
  end

  ## Conferences

  def conferences(rows) do
    rooms = Enum.group_by(rows.("v_conference_rooms"), & &1["conference_center_uuid"])

    centres =
      for c <- rows.("v_conference_centers"),
          [room | _] <- [rooms[c["conference_center_uuid"]] || [%{}]] do
        %{
          number: c["conference_center_extension"],
          name:
            blank(c["conference_center_name"]) || blank(room["conference_room_name"]) ||
              "Conference #{c["conference_center_extension"]}",
          pin: blank(room["participant_pin"]),
          admin_pin: blank(room["moderator_pin"]),
          options: if(room["wait_mod"] == true, do: "w")
        }
      end

    plain =
      for c <- rows.("v_conferences"),
          do: %{
            number: c["conference_extension"],
            name: blank(c["conference_name"]) || "Conference #{c["conference_extension"]}",
            pin: blank(c["conference_pin_number"]),
            admin_pin: nil,
            options: nil
          }

    centres ++ plain
  end

  @doc "A centre's rooms past its first, for the report (one room per number here)."
  def more_rooms(rows) do
    rows.("v_conference_rooms")
    |> Enum.group_by(& &1["conference_center_uuid"])
    |> Enum.flat_map(fn {_, [_first | more]} -> more end)
    |> Enum.map(
      &{:conference, "room #{&1["conference_room_name"]}",
       "one room per conference number here: give it its own number"}
    )
  end

  ## Paging

  def paging(rows) do
    members = Enum.group_by(rows.("v_paging_group_destinations"), & &1["paging_group_uuid"])

    for p <- rows.("v_paging_groups") do
      %{
        number: p["paging_group_extension"],
        name: blank(p["paging_group_name"]) || "Paging #{p["paging_group_extension"]}",
        members:
          for(
            m <- members[p["paging_group_uuid"]] || [],
            m["destination_enabled"] not in [false, "false"],
            n = blank(m["destination_number"]),
            do: n
          ),
        duplex: false
      }
    end
  end

  defp blank(v) when v in [nil, ""], do: nil
  defp blank(v), do: v
end
