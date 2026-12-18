defmodule QPBX.Migration.FusionPBXTest do
  use QPBX.DataCase, async: true

  import QPBX.Fixtures

  alias QPBX.{Core, Migration}
  alias QPBX.Migration.FusionPBXSample

  @actor {:system, "test"}
  setup do
    t = tenant_fixture()
    p = %Core.Scope{kind: :platform}

    {:ok, trunk} =
      Core.create_trunk(
        p,
        %{name: "T", auth_mode: "ip", addresses: [%{host: "192.0.2.46"}]},
        @actor
      )

    {:ok, _} =
      Core.create_did(p, %{number: "+97235551000", trunk_id: trunk.id, tenant_id: t.id}, @actor)

    path = FusionPBXSample.write!(tables())
    on_exit(fn -> File.rm(path) end)
    %{scope: Core.scope_for(user_fixture(t, "tenant_admin")), path: path}
  end

  defp tables do
    %{
      "v_extensions" => [
        ext("101", "Reception", %{"outbound_caller_id_number" => "035551000"}),
        ext("102", "Dr. Cohen", %{
          "follow_me_uuid" => "fm1",
          "follow_me_enabled" => true,
          "forward_busy_enabled" => true,
          "forward_busy_destination" => "0521110003",
          "do_not_disturb" => true
        })
      ],
      "v_follow_me_destinations" => [
        %{
          "follow_me_uuid" => "fm1",
          "follow_me_destination" => "0521110002",
          "follow_me_order" => 1
        }
      ],
      "v_voicemails" => [
        %{
          "voicemail_id" => "101",
          "voicemail_password" => "4321",
          "voicemail_mail_to" => "desk@example.com",
          "voicemail_file" => "attach",
          "voicemail_enabled" => true,
          "greeting_id" => 1
        },
        %{"voicemail_id" => "102", "voicemail_password" => "1111", "voicemail_enabled" => false}
      ],
      "v_devices" => [
        %{
          "device_uuid" => "d1",
          "device_address" => "80:5E:C0:AA:01:01",
          "device_template" => "yealink/t46u"
        },
        %{"device_uuid" => "d2", "device_address" => "0004f2aa0999", "device_vendor" => "polycom"}
      ],
      "v_device_lines" => [
        %{"device_uuid" => "d1", "line_number" => "1", "user_id" => "101", "enabled" => true}
      ],
      "v_device_keys" => [
        %{
          "device_uuid" => "d1",
          "device_key_id" => 1,
          "device_key_type" => "blf",
          "device_key_value" => "102",
          "device_key_label" => "Cohen"
        },
        %{
          "device_uuid" => "d1",
          "device_key_id" => 2,
          "device_key_type" => "speed_dial",
          "device_key_value" => "0521110009"
        }
      ],
      "v_destinations" => [
        %{
          "destination_type" => "inbound",
          "destination_number" => "035551000",
          "destination_actions" => [
            %{"destination_app" => "transfer", "destination_data" => "101 XML dental"}
          ],
          "destination_conditions" => [
            %{
              "condition_field" => "caller_id_number",
              "condition_expression" => "0521234567",
              "condition_app" => "transfer",
              "condition_data" => "102 XML dental"
            }
          ]
        }
      ],
      "v_ring_groups" => [
        %{
          "ring_group_uuid" => "rg1",
          "ring_group_extension" => "600",
          "ring_group_name" => "Front desk",
          "ring_group_strategy" => "sequence",
          "ring_group_call_timeout" => 30,
          "ring_group_timeout_app" => "transfer",
          "ring_group_timeout_data" => "*99101 XML dental"
        }
      ],
      "v_ring_group_destinations" => [
        %{"ring_group_uuid" => "rg1", "destination_number" => "102", "destination_delay" => 5},
        %{"ring_group_uuid" => "rg1", "destination_number" => "101", "destination_delay" => 0}
      ],
      "v_ivr_menus" => [
        %{
          "ivr_menu_uuid" => "m1",
          "ivr_menu_extension" => "5000",
          "ivr_menu_name" => "Main menu",
          "ivr_menu_greet_long" => "main-menu.wav",
          "ivr_menu_timeout" => 7000,
          "ivr_menu_max_failures" => 3,
          "ivr_menu_exit_app" => "transfer",
          "ivr_menu_exit_data" => "hangup"
        }
      ],
      "v_ivr_menu_options" => [
        %{
          "ivr_menu_uuid" => "m1",
          "ivr_menu_option_digits" => "1",
          "ivr_menu_option_action" => "menu-exec-app",
          "ivr_menu_option_param" => "transfer 600 XML dental"
        },
        %{
          "ivr_menu_uuid" => "m1",
          "ivr_menu_option_digits" => "2",
          "ivr_menu_option_action" => "menu-exec-app",
          "ivr_menu_option_param" => "transfer 700 XML dental"
        }
      ],
      "v_call_center_queues" => [
        %{
          "call_center_queue_uuid" => "q1",
          "queue_extension" => "700",
          "queue_name" => "Support",
          "queue_strategy" => "longest-idle-agent",
          "queue_max_wait_time" => 240,
          "queue_moh_sound" => "local_stream://dental/jazz",
          "queue_greeting" => "support-wait.wav",
          "queue_timeout_action" => "transfer:*99101 XML dental"
        }
      ],
      "v_call_center_agents" => [
        %{
          "call_center_agent_uuid" => "a1",
          "agent_contact" => "user/102@dental",
          "agent_call_timeout" => 25,
          "agent_wrap_up_time" => 15
        },
        %{
          "call_center_agent_uuid" => "a2",
          "agent_id" => "101",
          "agent_contact" => "{x=y}sofia/gateway/x/0521110009"
        }
      ],
      "v_call_center_tiers" => [
        %{
          "call_center_queue_uuid" => "q1",
          "call_center_agent_uuid" => "a2",
          "tier_level" => 2,
          "tier_position" => 1
        },
        %{
          "call_center_queue_uuid" => "q1",
          "call_center_agent_uuid" => "a1",
          "tier_level" => 1,
          "tier_position" => 1
        }
      ],
      "v_conference_centers" => [
        %{
          "conference_center_uuid" => "cc1",
          "conference_center_extension" => "800",
          "conference_center_name" => "Staff"
        }
      ],
      "v_conference_rooms" => [
        %{
          "conference_center_uuid" => "cc1",
          "conference_room_name" => "Staff",
          "participant_pin" => "4826",
          "moderator_pin" => "9173",
          "wait_mod" => true
        },
        %{
          "conference_center_uuid" => "cc1",
          "conference_room_name" => "Board",
          "participant_pin" => "5555"
        }
      ],
      "v_paging_groups" => [
        %{
          "paging_group_uuid" => "pg1",
          "paging_group_extension" => "900",
          "paging_group_name" => "All desks"
        }
      ],
      "v_paging_group_destinations" => [
        %{
          "paging_group_uuid" => "pg1",
          "destination_number" => "101",
          "destination_enabled" => "true"
        },
        %{"paging_group_uuid" => "pg1", "destination_number" => "102"}
      ],
      "v_call_flows" => [
        %{
          "call_flow_extension" => "30",
          "call_flow_name" => "Night mode",
          "call_flow_feature_code" => "*30",
          "call_flow_app" => "transfer",
          "call_flow_data" => "7000 XML dental",
          "call_flow_alternate_app" => "transfer",
          "call_flow_alternate_data" => "*99101 XML dental"
        }
      ],
      "v_dialplans" => [
        %{
          "dialplan_uuid" => "tc1",
          "app_uuid" => QPBX.Migration.FusionPBX.Dest.time_conditions_app(),
          "dialplan_number" => "7000",
          "dialplan_name" => "Hours"
        }
      ],
      "v_dialplan_details" =>
        tc_group(100, [{"mon", "12"}, {"mday", "25"}], "*99101") ++
          tc_group(500, [{"wday", "1-5"}, {"minute-of-day", "481-1020"}], "5000") ++
          tc_group(505, [{"wday", "6"}, {"time-of-day", "08:00-13:00"}], "5000") ++
          tc_group(999, [], "101"),
      "v_recordings" => [
        %{"recording_filename" => "main-menu.wav", "recording_name" => "Main Menu"}
      ],
      "v_call_block" => [
        %{
          "call_block_number" => "0599999999",
          "call_block_name" => "Spam",
          "call_block_direction" => "inbound",
          "call_block_enabled" => true
        },
        %{
          "call_block_number" => "1900",
          "call_block_direction" => "outbound",
          "call_block_enabled" => true
        }
      ],
      "v_contacts" => [%{"contact_uuid" => "c1", "contact_organization" => "Dental Supply"}],
      "v_contact_phones" => [%{"contact_uuid" => "c1", "phone_number" => "035559001"}]
    }
  end

  defp tc_group(g, conds, to) do
    row =
      &%{
        "dialplan_uuid" => "tc1",
        "dialplan_detail_group" => g,
        "dialplan_detail_order" => &1,
        "dialplan_detail_tag" => &2,
        "dialplan_detail_type" => &3,
        "dialplan_detail_data" => &4
      }

    [row.(10, "condition", "destination_number", "^7000$")] ++
      for({{k, v}, i} <- Enum.with_index(conds), do: row.(20 + i, "condition", k, v)) ++
      [row.(90, "action", "transfer", "#{to} XML dental")]
  end

  defp ext(n, name, more) do
    Map.merge(
      %{
        "extension" => n,
        "effective_caller_id_name" => name,
        "password" => "Secret-#{n}-pass",
        "call_timeout" => 25,
        "enabled" => true
      },
      more
    )
  end

  defp by_name(items), do: Map.new(items, &{&1.name, &1})

  test "extensions, phones, voicemail, numbers, contacts; the rest named", %{
    scope: scope,
    path: path
  } do
    assert {:ok, %{items: dry}} = Migration.fusionpbx_dry_run(scope, path)
    assert Core.list_extensions(scope) == []
    assert by_name(dry)["101 Reception"].status == :partial

    assert {:ok, %{items: items}} = Migration.fusionpbx_import(scope, path, @actor)
    i = by_name(items)

    assert "key 2 (speed_dial 0521110009) is not carried over" in i["101 Reception"].notes

    assert [%{status: :new}] = Enum.filter(items, &(&1.kind == :did))
    assert [%{status: :new} = by_caller] = Enum.filter(items, &(&1.kind == :inbound_rule))
    assert by_caller.name =~ "callers 0521234567"

    assert i["0599999999 Spam"].status == :new
    assert i["1900"].notes == ["only incoming calls from a number are blocked here"]
    assert i["600 Front desk"].status == :new
    assert i["phone 0004f2aa0999"].notes == ["no line on it registers as an extension"]
    assert i["Dental Supply"].status == :new

    exts = Map.new(Core.list_extensions(scope), &{&1.number, &1})
    [phone] = exts["101"].devices
    assert phone.mac == "805ec0aa0101"
    assert phone.model == "Yealink T46U"
    assert [%{position: 1, extension: "102", label: "Cohen"}] = phone.keys
    assert phone.sip_credential.username == "101"

    assert exts["102"].follow_me_enabled
    assert exts["102"].dnd
    assert exts["102"].forward_busy == "+972521110003"

    assert {:ok, %{items: again}} = Migration.fusionpbx_import(scope, path, @actor)
    # A number's destination is set again on every run.
    refute Enum.any?(again, &(&1.status == :new and &1.kind != :did))
  end

  test "routing: ring groups, menus, time conditions in FusionPBX's order, call flows", %{
    scope: scope,
    path: path
  } do
    assert {:ok, %{items: items}} = Migration.fusionpbx_import(scope, path, @actor)
    i = by_name(items)

    assert i["Main menu"].notes == []

    assert i["Hours"].notes == ["open except on the company's holidays"]
    assert i["Night mode"].notes == ["day/night: *283 switches it to night (it was *30)"]
    assert i["Main Menu"].status == :new
    assert i["spare"].status == :new
    assert i["sax (jazz hold music from FusionPBX)"].status == :new

    [rg] = Core.list_ring_groups(scope)
    exts = Map.new(Core.list_extensions(scope), &{&1.id, &1.number})
    assert rg.strategy == "sequential"
    assert Enum.map(rg.members, &exts[&1.extension_id]) == ["101", "102"]

    [menu] = Core.list_ivrs(scope)
    assert [%{key: "1", type: "ring_group"}, %{key: "2", type: "queue"}] = menu.options

    tcs = Map.new(Core.list_time_conditions(scope), &{&1.name, &1})
    hours = tcs["Hours"]
    assert hours.use_holidays
    assert {hours.open_type, hours.open_id} == {"time_condition", tcs["Hours (2)"].id}
    assert hours.closed_type == "voicemail"

    two = tcs["Hours (2)"]
    refute two.use_holidays

    assert [
             %{days: [7, 1, 2, 3, 4], from: "08:00", to: "17:00"},
             %{days: [5], from: "08:00", to: "13:00"}
           ] =
             two.rules

    assert {two.open_type, two.open_id} == {"ivr", menu.id}
    assert two.closed_type == "extension"

    night = tcs["Night mode"]
    assert {night.open_type, night.open_id} == {"time_condition", hours.id}
    assert length(Core.list_holidays(scope)) == 2
  end

  test "queues, conferences and paging groups", %{scope: scope, path: path} do
    assert {:ok, %{items: items}} = Migration.fusionpbx_import(scope, path, @actor)
    i = by_name(items)
    exts = Map.new(Core.list_extensions(scope), &{&1.id, &1.number})

    assert "its join announcement is not carried over" in i["700 Support"].notes
    assert "its agents' tier levels are one level here" in i["700 Support"].notes
    [q] = Core.list_queues(scope)

    assert {q.strategy, q.max_wait_seconds, q.ring_seconds, q.wrapup_seconds} ==
             {"longest_idle", 240, 25, 15}

    assert Enum.map(q.members, &exts[&1.extension_id]) == ["102", "101"]
    assert q.overflow_type == "voicemail"
    assert q.hold_prompt_id

    assert i["800 Staff"].notes == ["PINs"]
    [c] = Core.list_conferences(scope)
    assert c.wait_for_moderator
    assert c.pin_hash && c.moderator_pin_hash

    assert i["room Board"].notes == [
             "one room per conference number here: give it its own number"
           ]

    [p] = Core.list_paging_groups(scope)
    assert length(p.extension_ids) == 2
  end

  test "only: one company's part of a domain", %{scope: scope, path: path} do
    only = %{extensions: ["101"], queues: ["700"], time_conditions: ["Hours"], contacts: true}
    assert {:ok, %{items: items}} = Migration.fusionpbx_import(scope, path, @actor, only)

    assert [%{number: "101"}] = Core.list_extensions(scope)
    assert [q] = Core.list_queues(scope)
    assert length(q.members) == 1

    assert Enum.map(Core.list_time_conditions(scope), & &1.name) |> Enum.sort() == [
             "Hours",
             "Hours (2)"
           ]

    assert Core.list_ring_groups(scope) == []
    assert by_name(items)["Dental Supply"].status == :new
  end

  test "an archive that is not an export is refused", %{scope: scope} do
    path = Path.join(System.tmp_dir!(), "other-#{System.unique_integer([:positive])}.tar.gz")
    :ok = :erl_tar.create(String.to_charlist(path), [{~c"x.txt", "x"}], [:compressed])
    on_exit(fn -> File.rm(path) end)
    assert Migration.fusionpbx_dry_run(scope, path) == {:error, :not_an_export}
  end

  describe "the outside-line prefix from outbound routes (#87)" do
    alias QPBX.Migration.FusionPBX.ParseRouting

    defp outbound(routes) do
      plans =
        for {name, _} <- routes,
            do: %{
              "dialplan_uuid" => name,
              "app_uuid" => "8c914ec3-9fc0-8ab5-4cda-6c9288bdc9a3",
              "dialplan_enabled" => true
            }

      details =
        for {name, expr} <- routes,
            {type, data} <- [{"destination_number", expr}, {"bridge", "sofia/gateway/g/$1"}],
            do: %{
              "dialplan_uuid" => name,
              "dialplan_detail_tag" => if(type == "bridge", do: "action", else: "condition"),
              "dialplan_detail_type" => type,
              "dialplan_detail_data" => data
            }

      tables = %{"v_dialplans" => plans, "v_dialplan_details" => details}
      ParseRouting.outside_prefix(&Map.get(tables, &1, []))
    end

    test "outbound routes as patterns, with the digits the bridge adds and the PIN (#88)" do
      tables = %{
        "v_dialplans" => [
          %{
            "dialplan_uuid" => "r",
            "dialplan_name" => "Out",
            "app_uuid" => "8c914ec3-9fc0-8ab5-4cda-6c9288bdc9a3"
          },
          %{
            "dialplan_uuid" => "x",
            "dialplan_name" => "Odd",
            "app_uuid" => "8c914ec3-9fc0-8ab5-4cda-6c9288bdc9a3"
          }
        ],
        "v_dialplan_details" => [
          %{
            "dialplan_uuid" => "r",
            "dialplan_detail_tag" => "condition",
            "dialplan_detail_type" => "destination_number",
            "dialplan_detail_data" => "^9(0[2-9]\\d{7,8})$"
          },
          %{
            "dialplan_uuid" => "r",
            "dialplan_detail_tag" => "action",
            "dialplan_detail_type" => "set",
            "dialplan_detail_data" => "pin_number=4831"
          },
          %{
            "dialplan_uuid" => "r",
            "dialplan_detail_tag" => "action",
            "dialplan_detail_type" => "bridge",
            "dialplan_detail_data" => "sofia/gateway/g/1010$1"
          },
          %{
            "dialplan_uuid" => "x",
            "dialplan_detail_tag" => "condition",
            "dialplan_detail_type" => "destination_number",
            "dialplan_detail_data" => "^(?:00|\\+)(\\d+)$"
          },
          %{
            "dialplan_uuid" => "x",
            "dialplan_detail_tag" => "action",
            "dialplan_detail_type" => "bridge",
            "dialplan_detail_data" => "sofia/gateway/g/$1"
          }
        ]
      }

      rows = &Map.get(tables, &1, [])

      assert [%{name: "Out", pins: [%{pin: "4831"}], patterns: patterns}] =
               ParseRouting.outbound_routes(rows)

      assert patterns == [
               %{pass: "0[2-9]XXXXXXX", prefix: "9", cid: nil, prepend: "1010"},
               %{pass: "0[2-9]XXXXXXXX", prefix: "9", cid: nil, prepend: "1010"}
             ]

      assert [{:route, "Odd", _}] = ParseRouting.routes_left(rows)
    end

    test "one prefix for every route; emergency routes aside; none or mixed: nil" do
      assert outbound([{"m", "^9(05\\d{8})$"}, {"l", "^9(0[2-489]\\d{7})$"}, {"e", "^(100)$"}]) ==
               "9"

      assert outbound([{"m", "^(0\\d{8,9})$"}]) == nil
      assert outbound([{"m", "^9(05\\d{8})$"}, {"l", "^(0[2-489]\\d{7})$"}]) == nil
      assert outbound([]) == nil
    end
  end
end
