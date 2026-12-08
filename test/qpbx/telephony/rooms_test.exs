defmodule QPBX.Telephony.RoomsTest do
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.{Core, Storage, Telephony}
  alias QPBX.Events.{ConferenceEvent, RecordingReady}
  alias QPBX.Telephony.{Dialplan, Rooms}

  @actor {:system, "test"}

  setup do
    t = tenant_fixture()
    s = Core.scope_for(user_fixture(t, "tenant_admin"))
    {:ok, room} = Core.create_conference(s, %{name: "Board", number: "700"}, @actor)
    %{t: t, s: s, room: room}
  end

  # A call process of its own (a registration lives as long as its process).
  defp caller(room, media, arg \\ "qpbx-x@qpbx") do
    me = self()

    pid =
      spawn(fn ->
        send(me, {:apps, Rooms.place([{"answer", ""}, {"conference", arg}], room, media)})
        Process.sleep(:infinity)
      end)

    assert_receive {:apps, apps}
    {pid, apps}
  end

  test "the first caller starts the room where its call is; the next on another server is bridged there",
       %{room: room} do
    assert Rooms.host(room.id) == nil
    {first, apps} = caller(room, "10.0.0.1")
    assert {"conference", "qpbx-x@qpbx"} in apps
    assert Rooms.host(room.id) == "10.0.0.1"

    {_, apps} = caller(room, "10.0.0.2", "qpbx-x@qpbx+flags{wait-mod}")

    assert {"bridge",
            "{sip_h_X-QPBX-Conference=#{room.id};wait}sofia/qpbx/conference@10.0.0.1:5080"} in apps

    {_, apps} = caller(room, "10.0.0.2", "qpbx-x@qpbx+flags{moderator}")
    assert Enum.any?(apps, &match?({"bridge", "{sip_h_X-QPBX-Conference=" <> _}, &1))
    {_, apps} = caller(room, "10.0.0.1")
    assert {"conference", "qpbx-x@qpbx"} in apps

    # Its calls end: the room is nowhere until someone joins again.
    Process.exit(first, :kill)
    for {pid, _} <- Registry.lookup(QPBX.Telephony.Rooms, room.id), do: Process.exit(pid, :kill)
    Process.sleep(50)
    assert Rooms.host(room.id) == nil
  end

  test "the other server joins a bridged caller to the room at once; anything else is parked",
       %{room: room} do
    req = &%{"variable_sip_h_X-QPBX-Conference" => &1}
    xml = Dialplan.xml(req.("#{room.id};moderator"))
    assert xml =~ ~s(data="qpbx-#{room.id}@qpbx+flags{moderator}")
    assert xml =~ ~s(data="qpbx_room_leg=true")
    assert Dialplan.xml(req.("#{room.id};participant")) =~ ~s(data="qpbx-#{room.id}@qpbx")
    assert Dialplan.xml(req.("#{room.id};wait")) =~ "+flags{wait-mod}"

    for bad <- ["#{room.id};boss", "not-a-room;moderator", "#{room.id}\"/><x;moderator", ""],
        do: assert(Dialplan.xml(req.(bad)) =~ ~s(application="park"))

    # Its call record is the caller's own call's (on the first server), not a second one.
    assert :skip =
             QPBX.Telephony.Cdrs.from_json(%{
               "variables" => %{"uuid" => Ecto.UUID.generate(), "qpbx_room_leg" => "true"}
             })
  end

  test "FreeSWITCH's list as members, moderator, muted, talking" do
    conf = %{
      "locked" => true,
      "recording" => false,
      "members" => [
        %{"type" => "recording_node", "id" => 9},
        %{
          "type" => "caller",
          "id" => 8,
          "uuid" => "u8",
          "caller_id_number" => "102",
          "caller_id_name" => "Dana",
          "join_time" => 40,
          "flags" => %{"is_moderator" => true, "can_speak" => false, "talking" => false}
        },
        %{
          "type" => "caller",
          "id" => 7,
          "uuid" => "u7",
          "caller_id_number" => "101",
          "flags" => %{"can_speak" => true, "talking" => true}
        }
      ]
    }

    assert %{live: true, locked: true, recording: false, members: [m7, m8]} = Rooms.parse(conf)
    assert %{id: 7, number: "101", moderator: false, muted: false, talking: true} = m7
    assert %{id: 8, name: "Dana", moderator: true, muted: true, seconds: 40} = m8
  end

  test "controls: refused when nobody is in the room, for another tenant's room, outside the plan",
       %{t: t, s: s, room: room} do
    assert %{live: false, members: []} = Telephony.conference_live(s, room.id)
    assert {:error, :not_live} = Telephony.conference_action(s, room.id, "lock", nil, @actor)
    assert {:error, :bad_action} = Telephony.conference_action(s, room.id, "explode", nil, @actor)
    refute Core.plan_feature?(Core.get_tenant!(t.id), "recording")
    assert {:error, :not_in_plan} = Telephony.conference_action(s, room.id, "record", nil, @actor)

    other = Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))

    assert_raise Ecto.NoResultsError, fn ->
      Telephony.conference_action(other, room.id, "lock", nil, @actor)
    end

    assert_raise Ecto.NoResultsError, fn -> Telephony.conference_live(other, room.id) end
  end

  test "FreeSWITCH's room events become ConferenceEvents of the room's tenant", %{
    t: t,
    room: room
  } do
    QPBX.Events.subscribe(ConferenceEvent)

    base = %{
      "Conference-Name" => "qpbx-#{room.id}",
      "Event-Subclass" => "conference::maintenance"
    }

    QPBX.Telephony.Calls.dispatch(
      Map.merge(base, %{
        "Action" => "add-member",
        "Member-ID" => "7",
        "Member-Type" => "moderator",
        "Unique-ID" => "u7",
        "Caller-Caller-ID-Number" => "101"
      })
    )

    assert_receive {:event,
                    %ConferenceEvent{
                      type: "joined",
                      tenant_id: tid,
                      conference_id: rid,
                      member_id: 7,
                      moderator: true,
                      number: "101"
                    }}
                   when tid == t.id and rid == room.id

    Rooms.event(Map.merge(base, %{"Action" => "lock"}))
    assert_receive {:event, %ConferenceEvent{type: "locked", member_id: nil}}

    # Talking, other rooms and unknown rooms are not announced.
    Rooms.event(Map.merge(base, %{"Action" => "start-talking"}))
    Rooms.event(%{"Conference-Name" => "qpbx-#{Ecto.UUID.generate()}", "Action" => "lock"})
    Rooms.event(%{"Conference-Name" => "other", "Action" => "lock"})
    refute_receive {:event, %ConferenceEvent{}}, 100
  end

  test "a finished recording of the room is stored with the recordings (direction conference)",
       %{t: t, s: s, room: room} do
    QPBX.Events.subscribe(RecordingReady)
    File.mkdir_p!(Storage.temp_dir())
    started = System.os_time(:second) - 60
    path = Path.join(Storage.temp_dir(), "conf-#{room.id}-#{started}.mp3")
    File.write!(path, :binary.copy("x", 4096))
    conf_uuid = Ecto.UUID.generate()

    Rooms.event(%{
      "Conference-Name" => "qpbx-#{room.id}",
      "Conference-Unique-ID" => conf_uuid,
      "Action" => "stop-recording",
      "Path" => path,
      "QPBX-Media-Host" => "127.0.0.1"
    })

    assert_receive {:event, %RecordingReady{call_id: ^conf_uuid, from: "Board", to: "700"}}, 5_000
    # The store finishes (the plan's storage checked, the plain file removed) just after.
    assert Enum.any?(1..50, fn _ -> not File.exists?(path) or (Process.sleep(20) && false) end)

    assert [%{direction: "conference", started_at: at, tenant_id: tid}] =
             Telephony.list_recordings(s, %{"direction" => "conference"})

    assert tid == t.id and DateTime.to_unix(at) == started

    # A file not of ours (another folder, another name) is left alone.
    Rooms.event(%{
      "Conference-Name" => "qpbx-#{room.id}",
      "Action" => "stop-recording",
      "Path" => "/etc/passwd",
      "QPBX-Media-Host" => "127.0.0.1"
    })

    refute_receive {:event, %RecordingReady{}}, 300
  end
end
