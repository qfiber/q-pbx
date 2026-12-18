defmodule QPBX.Migration.FreePBXFeaturesTest do
  @moduledoc """
  The FreePBX importer's queues, conferences, paging, day/night, holidays, misc destinations,
  blocked numbers, contacts, parking, forwarding and do not disturb, in the shapes FreePBX 17
  writes them (taken from a real backup of the lab's sample company).
  """
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.{Core, Migration}
  alias QPBX.Migration.FreePBX.ParseFeatures
  alias QPBX.Migration.FreePBXSample

  @actor {:system, "test"}

  setup do
    t = tenant_fixture()
    scope = Core.scope_for(user_fixture(t, "tenant_admin"))
    p = %Core.Scope{kind: :platform}

    {:ok, trunk} =
      Core.create_trunk(
        p,
        %{name: "T", auth_mode: "ip", addresses: [%{host: "192.0.2.45"}]},
        @actor
      )

    {:ok, _} =
      Core.create_did(p, %{number: "+972312345678", trunk_id: trunk.id, tenant_id: t.id}, @actor)

    path = FreePBXSample.write!(Map.new(modules()))
    on_exit(fn -> File.rm(path) end)
    %{scope: scope, path: path}
  end

  # The routes' prefixes: the mobile pattern's and the landline pattern's.
  defp modules(mobile_prefix \\ "9", landline_prefix \\ "") do
    m = &FreePBXSample.module/2

    [
      m.("Core", %{
        "Users" => %{
          "users" =>
            for(
              {n, name} <- [{"201", "Dana"}, {"202", "Lior"}, {"203", "Shiri"}],
              do: %{"extension" => n, "name" => name, "voicemail" => "novm", "ringtimer" => 0}
            )
        },
        "Did" => [
          %{"extension" => "0312345678", "cidnum" => "", "destination" => "app-daynight,0,1"}
        ],
        "Trunks" => %{"trunks" => [%{"channelid" => "Carrier A"}]},
        "Routing" => [
          %{
            "name" => "Israel",
            "emergency_route" => "",
            "password" => "",
            "patterns" => [
              %{"match_pattern_prefix" => mobile_prefix, "match_pattern_pass" => "05XXXXXXXX"},
              %{
                "match_pattern_prefix" => landline_prefix,
                "match_pattern_pass" => "0[2-489]XXXXXXX"
              }
            ]
          },
          %{
            "name" => "Emergency",
            "emergency_route" => "YES",
            "patterns" => [%{"match_pattern_pass" => "1XX"}]
          }
        ]
      }),
      m.("Findmefollow", %{
        "tables" => %{"findmefollow" => [%{"grpnum" => "202", "grplist" => "202-0521110002#"}]},
        "fmstatus" => [%{"grpnum" => "202", "ddial" => false}]
      }),
      m.("Callforward", %{
        "data" => %{
          "203" => %{"numbers" => %{"CF" => "0521110003", "CFB" => "201", "CFU" => false}}
        }
      }),
      m.("Donotdisturb", %{"astdb" => %{"/DND/201" => "YES"}}),
      m.("Queues", %{
        "tables" => %{
          "queues_config" => [
            %{
              "extension" => "700",
              "descr" => "Support",
              "maxwait" => "300",
              "dest" => "ext-miscdests,1,1",
              "joinannounce_id" => 5
            }
          ],
          "queues_details" => [
            %{"id" => "700", "keyword" => "strategy", "data" => "rrmemory"},
            %{"id" => "700", "keyword" => "timeout", "data" => "20"},
            %{"id" => "700", "keyword" => "member", "data" => "Local/201@from-queue/n,0"},
            %{"id" => "700", "keyword" => "announce-position", "data" => "yes"},
            %{"id" => "700", "keyword" => "announce-frequency", "data" => "30"}
          ]
        },
        "astdb" => [%{"QPENALTY" => %{"700/agents/202" => "1"}}]
      }),
      m.("Conferences", %{
        "data" => [
          %{
            "exten" => "800",
            "description" => "Staff",
            "userpin" => "1234",
            "adminpin" => "9876",
            "options" => ""
          }
        ]
      }),
      m.("Paging", %{
        "data" => [
          %{
            "page_group" => "900",
            "description" => "All desks",
            "duplex" => 0,
            "plist" => ["201", "202", "299"]
          }
        ]
      }),
      m.("Daynight", %{
        "tables" => %{
          "daynight" => [
            %{"ext" => "0", "dmode" => "day", "dest" => "ext-queues,700,1"},
            %{"ext" => "0", "dmode" => "night", "dest" => "ext-meetme,800,1"},
            %{"ext" => "0", "dmode" => "fc_description", "dest" => "Night mode"}
          ]
        }
      }),
      m.("Miscdests", [%{"id" => 1, "description" => "Doctor mobile", "destdial" => "0521110002"}]),
      m.("Blacklist", %{
        "data" => [
          %{"number" => "0599999999", "description" => "Spam caller"},
          %{"number" => "dest", "description" => "app-blackhole,hangup,1"}
        ]
      }),
      m.("Disa", [%{"disa_id" => 1, "displayname" => "Staff line"}]),
      m.("Directory", %{"directories" => [], "entries" => []}),
      m.("Userman", %{"usermantables" => %{"userman_users" => [%{"id" => 1}, %{"id" => 2}]}}),
      m.("Contactmanager", %{
        "data" => [
          %{
            "groupname" => "Suppliers",
            "grouptype" => "external",
            "displayname" => "Lab Services",
            "company" => "Lab Services",
            "phone_1_number" => "0521119002",
            "phone_2_number" => "035559002"
          },
          %{
            "groupname" => "User Manager Group",
            "grouptype" => "internal",
            "displayname" => "Dana"
          }
        ]
      }),
      m.("Parking", %{
        "settings" => %{
          "parkext" => "70",
          "parkpos" => "71",
          "numslots" => 10,
          "parkingtime" => 45
        }
      }),
      m.("Timeconditions", %{
        "tables" => %{
          "timeconditions" => [
            %{
              "timeconditions_id" => 2,
              "displayname" => "Holiday check",
              "time" => 2,
              "truegoto" => "ext-meetme,800,1",
              "falsegoto" => "app-daynight,0,1"
            }
          ],
          "timegroups_details" => [
            %{"timegroupid" => 2, "time" => "*|*|25|dec"},
            %{"timegroupid" => 2, "time" => "*|*|10-12|apr"}
          ]
        }
      }),
      m.("Ringgroups", %{"groups" => []}),
      m.("Ivr", %{"ivrs" => %{}}),
      m.("Announcement", [])
    ]
  end

  defp by_kind(items, kind), do: Enum.filter(items, &(&1.kind == kind))

  test "the dry run lists every new kind and writes nothing", %{scope: scope, path: path} do
    assert {:ok, %{items: items}} = Migration.freepbx_dry_run(scope, path)

    for kind <- [:queue, :conference, :paging, :blocked, :contact, :parking] do
      assert [%{status: s} | _] = by_kind(items, kind), "#{kind} missing"
      assert s in [:new, :partial]
    end

    assert [%{status: :skipped}] = by_kind(items, :trunk)

    assert [%{name: "Israel", status: :partial}, %{name: "Emergency", status: :skipped}] =
             by_kind(items, :route)

    # No rule allows every outside number here, so nothing to name.
    assert by_kind(items, :dial_rule) == []
    assert length(by_kind(items, :holiday)) == 4
    assert Core.list_queues(scope) == [] and Core.list_contacts(scope) == []
  end

  test "the import makes them, wired together; a second run changes nothing", %{
    scope: scope,
    path: path
  } do
    assert {:ok, %{items: items}} = Migration.freepbx_import(scope, path, @actor)
    exts = Map.new(Core.list_extensions(scope), &{&1.number, &1})

    # Follow-me as it was (on), forwarding and do not disturb.
    assert %{follow_me_enabled: true, follow_me_numbers: ["+972521110002"]} = exts["202"]

    assert %{forward_always: "+972521110003", forward_busy: "201", forward_no_answer: nil} =
             exts["203"]

    assert exts["201"].dnd and not exts["202"].dnd

    # The queue: round robin, both agents (one logged in and out), its failover the misc number.
    [q] = Core.list_queues(scope)

    assert %{number: "700", strategy: "round_robin", ring_seconds: 20, announce_seconds: 30} = q
    assert Enum.map(q.members, & &1.extension_id) == [exts["201"].id, exts["202"].id]
    assert %{overflow_type: "external", overflow_number: "+972521110002"} = q
    assert Enum.any?(hd(by_kind(items, :queue)).notes, &(&1 =~ "join announcement"))

    # The conference with both PINs; paging without the extension not in the backup.
    [c] = Core.list_conferences(scope)
    # FreePBX's 1234 and 9876 are too easy here: new PINs, in the report.
    assert [_, _] = Enum.filter(hd(by_kind(items, :conference)).notes, &(&1 =~ "new"))

    assert %{number: "800", name: "Staff"} = c
    assert c.pin_hash != nil and c.moderator_pin_hash != nil

    [pg] = Core.list_paging_groups(scope)
    assert pg.extension_ids == [exts["201"].id, exts["202"].id]

    # Day/night: always open (day: the queue), closed by its code (night: the conference).
    tcs = Map.new(Core.list_time_conditions(scope), &{&1.name, &1})
    dn = tcs["Night mode"]
    assert %{open_type: "queue", closed_type: "conference", use_holidays: false} = dn
    assert dn.open_id == q.id and dn.closed_id == c.id
    assert Core.time_condition_open?(dn, [], DateTime.utc_now(), "Etc/UTC")

    # The holiday list: holidays, and a time condition open except then, the other way round.
    hc = tcs["Holiday check"]
    assert %{use_holidays: true, open_type: "time_condition", closed_type: "conference"} = hc
    assert hc.open_id == dn.id
    holidays = Core.list_holidays(scope)
    assert length(holidays) == 4

    assert Enum.any?(
             holidays,
             &(&1.starts_on.month == 4 and &1.starts_on.day == 10 and &1.ends_on.day == 12)
           )

    assert Enum.any?(holidays, &(&1.starts_on.month == 12 and &1.starts_on.day == 25))
    [h | _] = holidays

    refute Core.time_condition_open?(
             hc,
             holidays,
             DateTime.new!(h.starts_on, ~T[12:00:00]),
             "Etc/UTC"
           )

    # The number to the day/night switch; blocked numbers, contacts and parking.
    [did] = Core.list_dids(scope)
    assert did.destination_type == "time_condition" and did.destination_id == dn.id

    assert [%{did_id: nil, pattern: "0599999999", action: "block", name: "Spam caller"}] =
             Core.list_inbound_rules(scope)

    assert [%{name: "Lab Services", numbers: ["+972521119002", "+97235559002"]}] =
             Core.list_contacts(scope)

    assert %{number: "70", first_slot: 71, slots: 10, timeout_seconds: 45} = Core.parking(scope)

    # Outbound routes: their patterns allowed (any other number has no rule: blocked); the
    # route's prefix 9 noted (phones dial the number itself here).
    rules = Core.list_dial_rules(scope)

    assert Enum.sort(Enum.map(rules, &{&1.pattern, &1.action})) ==
             [{"05XXXXXXXX", "allow"}, {"0[2-489]XXXXXXX", "allow"}]

    assert Enum.any?(hd(by_kind(items, :route)).notes, &(&1 =~ "dialled 9 before"))
    compiled = QPBX.Core.DialRules.of(scope.tenant_id, Core.number_rule(scope))
    assert {:allow, _, _} = Core.dial_decision(compiled, nil, "+972521234567")
    assert {:allow, _, _} = Core.dial_decision(compiled, nil, "+97231234567")
    assert {:block, _, _} = Core.dial_decision(compiled, nil, "+97251234567")
    assert {:block, _, _} = Core.dial_decision(compiled, nil, "+442079460123")

    # Again: nothing doubles.
    assert {:ok, %{items: again}} = Migration.freepbx_import(scope, path, @actor)
    assert Enum.all?(again, &(&1.kind == :did or &1.status in [:exists, :skipped]))
    assert length(Core.list_holidays(scope)) == 4 and length(Core.list_inbound_rules(scope)) == 1
    assert length(Core.list_dial_rules(scope)) == 2
  end

  test "a rule allowing every outside number is named: the routes' limits need it gone", %{
    scope: scope,
    path: path
  } do
    rule = allow_outside(scope)
    assert {:ok, %{items: items}} = Migration.freepbx_dry_run(scope, path)

    assert [%{name: "All outside numbers", status: :partial, notes: [note]}] =
             by_kind(items, :dial_rule)

    assert note =~ "remove it"
    assert Core.list_dial_rules(scope) == [rule]
  end

  test "routes that all strip 6 make it the outside-line prefix, required (#87)", %{scope: scope} do
    path = FreePBXSample.write!(Map.new(modules("6", "6")))
    on_exit(fn -> File.rm(path) end)

    assert {:ok, %{items: dry}} = Migration.freepbx_dry_run(scope, path)
    assert [%{name: "outside-line prefix 6", status: :new}] = by_kind(dry, :call_settings)
    assert Core.call_settings(scope).outside_prefix == nil

    assert {:ok, %{items: items}} = Migration.freepbx_import(scope, path, @actor)
    assert [%{status: :new}] = by_kind(items, :call_settings)
    refute Enum.any?(hd(by_kind(items, :route)).notes, &(&1 =~ "dialled 6 before"))
    assert %{outside_prefix: "6", outside_prefix_only: true} = Core.call_settings(scope)

    assert {:ok, %{items: again}} = Migration.freepbx_import(scope, path, @actor)
    assert [%{status: :exists}] = by_kind(again, :call_settings)
  end

  test "9 for every route, but the paging group is 900: left out, named (#87)", %{scope: scope} do
    path = FreePBXSample.write!(Map.new(modules("9", "9")))
    on_exit(fn -> File.rm(path) end)

    assert {:ok, %{items: items}} = Migration.freepbx_import(scope, path, @actor)
    assert [%{status: :skipped, notes: [note]}] = by_kind(items, :call_settings)
    assert note =~ "900"
    assert Enum.any?(hd(by_kind(items, :route)).notes, &(&1 =~ "dialled 9 before"))
    assert Core.call_settings(scope).outside_prefix == nil
  end

  test "a route's PINs, time group, caller ID match and prepended digits are carried (#88)", %{
    scope: scope
  } do
    files = Map.new(modules())

    edit = fn files, name, fun ->
      Map.update!(
        files,
        "modulejson/#{name}.json",
        &(&1 |> Jason.decode!() |> fun.() |> Jason.encode!())
      )
    end

    abroad = %{
      "route_id" => 3,
      "name" => "Abroad",
      "emergency_route" => "",
      "password" => "4831",
      "time_group_id" => 5,
      "patterns" => [
        %{"match_pattern_prefix" => "", "match_pattern_pass" => "00.", "match_cid" => "_20[12]"},
        %{
          "match_pattern_prefix" => "",
          "match_pattern_pass" => "03XXXXXXX",
          "prepend_digits" => "1010"
        }
      ]
    }

    files =
      files
      |> edit.("Core", &update_in(&1, ["configs", "Routing"], fn r -> r ++ [abroad] end))
      |> edit.("Timeconditions", fn j ->
        update_in(
          j,
          ["configs", "tables", "timegroups_details"],
          &(&1 ++ [%{"timegroupid" => 5, "time" => "08:00-18:00|mon-fri|*|*"}])
        )
      end)
      |> Map.merge(
        Map.new([
          FreePBXSample.module("Pinsets", %{
            "listPinsets" => [
              %{"pinsets_id" => 1, "passwords" => "5038\n7290", "description" => "Managers"}
            ],
            "pinsetUsage" => [%{"pinsets_id" => 1, "dispname" => "routing", "foreign_id" => 3}]
          })
        ])
      )

    path = FreePBXSample.write!(files)
    on_exit(fn -> File.rm(path) end)
    trunk = hd(Core.list_trunks(%Core.Scope{kind: :platform}))

    {:ok, home} =
      Core.create_route(
        scope,
        %{name: "IL", prefixes: ["+972"], destination_class: "local", trunk_ids: [trunk.id]},
        @actor
      )

    assert {:ok, %{items: items}} = Migration.freepbx_import(scope, path, @actor)
    route = Enum.find(items, &(&1.kind == :route and &1.name == "Abroad"))
    assert route.status == :new, inspect(route)

    [hours] = for tc <- Core.list_time_conditions(scope), tc.name == "Abroad hours", do: tc

    assert [%{days: [1, 2, 3, 4, 5], from: "08:00", to: "18:00"}] =
             Enum.map(hours.rules, &Map.take(&1, [:days, :from, :to]))

    by_ext = Map.new(Core.list_extensions(scope), &{&1.id, &1.number})
    rules = for r <- Core.list_dial_rules(scope), r.name =~ "Abroad", do: r
    # 00. only for 201 and 202, in its hours, with its own PIN and the set's two.
    abroad_rules = Enum.filter(rules, &(&1.pattern == "00."))

    assert Enum.sort(for(r <- abroad_rules, do: {r.target_type, by_ext[r.target_id]})) == [
             {"extension", "201"},
             {"extension", "202"}
           ]

    assert Enum.all?(rules, &(&1.time_condition_id == hours.id))

    assert Enum.map(hd(abroad_rules).pins, & &1.name) |> Enum.sort() == [
             "Managers 1",
             "Managers 2",
             "Route PIN 1"
           ]

    # 1010 before 0XXXXXXXX (whose first example, 012345678, is no number here):
    # on the company's route, which then sends them in national form.
    assert %{strip_digits: 4, add_prefix: "10100"} = Core.get_route!(scope, home.id)
  end

  test "a backup number that is an emergency number here gets the next free one", %{
    scope: scope,
    path: path
  } do
    p = %Core.Scope{kind: :platform}

    {:ok, trunk} =
      Core.create_trunk(
        p,
        %{name: "E", auth_mode: "ip", addresses: [%{host: "192.0.2.46"}]},
        @actor
      )

    {:ok, _} = Core.create_emergency_route(p, %{number: "202", trunk_id: trunk.id}, @actor)

    assert {:ok, %{items: items}} = Migration.freepbx_import(scope, path, @actor)
    assert %{status: :partial, notes: notes} = Enum.find(items, &(&1.name =~ ~r/^202 /))
    # 203 is in the backup too.
    assert "202 is an emergency number here: it is 204 now, and so is its phone's SIP login" in notes

    exts = Map.new(Core.list_extensions(scope), &{&1.number, &1})
    refute Map.has_key?(exts, "202")
    new = exts["204"]
    assert [%{sip_credential: %{username: "204"}}] = new.devices

    # The queue and the paging group that had 202 have it under its new number.
    [q] = Core.list_queues(scope)
    assert Enum.any?(q.members, &(&1.extension_id == new.id))
    [pg] = Core.list_paging_groups(scope)
    assert new.id in pg.extension_ids

    # Again: found under its new number.
    assert {:ok, %{items: again}} = Migration.freepbx_import(scope, path, @actor)
    assert %{status: :exists} = Enum.find(again, &(&1.name =~ ~r/^202 /))
  end

  test "what modules the import does not carry hold is named; empty ones say nothing", %{
    scope: scope,
    path: path
  } do
    assert {:ok, %{items: items}} = Migration.freepbx_dry_run(scope, path)
    other = for i <- items, i.kind == :other, do: {i.name, i.status}
    assert other == [{"DISA Staff line", :skipped}, {"2 FreePBX users", :skipped}]
  end

  test "holiday dates: the next two times each comes" do
    alias QPBX.Migration.Import.Routing
    today = ~D[2026-12-26]

    assert [{~D[2027-12-25], ~D[2027-12-25]}, {~D[2028-12-25], ~D[2028-12-25]}] =
             Routing.dates("*|*|25|dec", today)

    assert [{~D[2027-04-10], ~D[2027-04-12]}, _] = Routing.dates("*|*|10-12|apr", today)

    assert [{~D[2027-02-01], ~D[2027-02-28]}, {~D[2028-02-01], ~D[2028-02-29]}] =
             Routing.dates("*|*|*|feb", today)

    assert [{~D[2026-12-31], _} | _] = Routing.dates("*|*|31|dec", today)
    assert [] = Routing.dates("*|*|x|dec", today)
  end

  test "a FreePBX 16 parking lot (not nested under settings) is read the same" do
    lot = %{"parkext" => "70", "parkpos" => "71", "numslots" => "10", "parkingtime" => "45"}
    want = %{number: "70", first_slot: 71, slots: 10, timeout_seconds: 45}
    p16 = %{"Parking" => %{"configs" => lot}}
    p17 = %{"Parking" => %{"configs" => %{"settings" => lot}}}
    assert ParseFeatures.parse(p16).parking == want
    assert ParseFeatures.parse(p17).parking == want
  end
end
