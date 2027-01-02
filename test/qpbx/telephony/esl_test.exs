defmodule QPBX.Telephony.ESLTest do
  use QPBX.DataCase, async: false
  use Oban.Testing, repo: QPBX.Repo
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Telephony.{Admission, Cache, Call, Callbacks, PushWake, Usage}
  alias QPBX.Telephony.ESL.{Connection, Frame}

  @actor {:system, "test"}

  describe "frames" do
    test "headers, bodies split across reads, several frames at once" do
      event = Jason.encode!(%{"Event-Name" => "CHANNEL_PARK", "Unique-ID" => "u1"})

      data =
        "Content-Type: auth/request\n\nContent-Length: #{byte_size(event)}\nContent-Type: text/event-json\n\n#{event}"

      {part, rest} = String.split_at(data, 40)
      assert {[%{headers: %{"Content-Type" => "auth/request"}}], buffer} = Frame.parse(part)
      assert {[%{body: %{"Unique-ID" => "u1"}}], ""} = Frame.parse(buffer <> rest)

      assert {[%{body: "+OK 1"}], ""} =
               Frame.parse("Content-Type: api/response\nContent-Length: 5\n\n+OK 1")

      # A carrier's Latin-1 name in an event: the event still arrives.
      event = ~s({"Unique-ID":"u1","Caller-Caller-ID-Name":"M\xFCller"})

      assert {[%{body: %{"Unique-ID" => "u1", "Caller-Caller-ID-Name" => "Mller"}}], ""} =
               Frame.parse(
                 "Content-Length: #{byte_size(event)}\nContent-Type: text/event-json\n\n#{event}"
               )
    end
  end

  test "a line break in a command does not begin another one" do
    assert IO.iodata_to_binary(Frame.command("bgapi x\n\nbgapi system id", [{"a", "b\r\nc: d"}])) ==
             "bgapi x  bgapi system id\na: b  c: d\n\n"
  end

  test "call outcomes" do
    assert Call.outcome(%{"variable_originate_disposition" => "SUCCESS"}) == :answered
    assert Call.outcome(%{"variable_originate_disposition" => "USER_BUSY"}) == :busy
    # Answered and hung up during the recording before connecting (#29): busy, not a failure.
    assert Call.outcome(%{"variable_originate_disposition" => "NORMAL_CLEARING"}) == :busy
    assert Call.outcome(%{"variable_originate_disposition" => "NO_ANSWER"}) == :no_answer

    assert Call.outcome(%{"variable_originate_disposition" => "USER_NOT_REGISTERED"}) ==
             :no_answer

    assert Call.outcome(%{"variable_originate_disposition" => "ORIGINATOR_CANCEL"}) == :cancelled

    assert Call.outcome(%{"variable_originate_disposition" => "NORMAL_TEMPORARY_FAILURE"}) ==
             :failed
  end

  describe "against a fake FreeSWITCH" do
    setup do
      {:ok, listen} = :gen_tcp.listen(0, [:binary, active: false, packet: :raw, reuseaddr: true])
      {:ok, port} = :inet.port(listen)
      old = Application.get_env(:qpbx, QPBX.Telephony)

      Application.put_env(:qpbx, QPBX.Telephony,
        esl_port: port,
        esl_password: "secret-pass",
        esl_lost_ms: 300
      )

      on_exit(fn ->
        Application.put_env(:qpbx, QPBX.Telephony, old || [])
        # Calls the fake FreeSWITCH never hangs up.
        for {_, pid, _, _} <- DynamicSupervisor.which_children(QPBX.Telephony.CallSupervisor),
            do: DynamicSupervisor.terminate_child(QPBX.Telephony.CallSupervisor, pid)
      end)

      Cache.clear()

      start_supervised!({Connection, "127.0.0.1"})
      fs = accept(listen)

      tenant = tenant_fixture()
      scope = Core.scope_for(user_fixture(tenant))
      allow_outside(scope)
      {:ok, e101} = Core.create_extension(scope, %{number: "101", name: "Reception"}, @actor)

      {:ok, e102} =
        Core.create_extension(scope, %{number: "102", name: "Sales", forward_busy: "101"}, @actor)

      {:ok, _, _} = Core.add_device(scope, e101, %{label: "desk", kind: "desk_phone"}, @actor)
      {:ok, _, _} = Core.add_device(scope, e102, %{label: "desk", kind: "desk_phone"}, @actor)
      %{fs: fs, tenant: tenant, listen: listen}
    end

    test "emergency routes reach FreeSWITCH as global variables for its fallback (#57)", %{
      fs: fs,
      tenant: t
    } do
      p = Core.scope_for(platform_admin_fixture())

      {:ok, trunk} =
        Core.create_trunk(
          p,
          %{name: "Carrier", auth_mode: "ip", addresses: [%{host: "192.0.2.70"}]},
          @actor
        )

      {:ok, _} =
        Core.create_did(p, %{number: "+97221234567", trunk_id: trunk.id, tenant_id: t.id}, @actor)

      {:ok, route} = Core.create_emergency_route(p, %{number: "100", trunk_id: trunk.id}, @actor)
      Cache.clear()
      start_supervised!(QPBX.Telephony.EmergencyFallback)
      QPBX.Telephony.EmergencyFallback.connected("127.0.0.1")

      name = "api global_setvar qpbx_em_#{t.id}_100="
      assert ^name <> "'" <> value = recv_command(fs)
      send_frame(fs, "Content-Type: api/response\nContent-Length: 3\n\n+OK")
      dial = String.trim_trailing(value, "'")
      assert dial =~ "origination_caller_id_number=+97221234567"
      assert dial =~ "sofia/qpbx/100@192.0.2.70"

      # Removed: unset.
      {:ok, _} = Core.delete_emergency_route(p, route.id, @actor)
      assert recv_command(fs) == name
      send_frame(fs, "Content-Type: api/response\nContent-Length: 3\n\n+OK")
    end

    test "an emergency call carries the caller's location as a PIDF-LO when its trunk says so (#61)",
         %{fs: fs, tenant: t} do
      p = Core.scope_for(platform_admin_fixture())
      scope = Core.scope_for(user_fixture(t, "tenant_admin"))

      {:ok, trunk} =
        Core.create_trunk(
          p,
          %{
            name: "NG",
            auth_mode: "ip",
            addresses: [%{host: "192.0.2.70"}],
            emergency_location: "with_call"
          },
          @actor
        )

      {:ok, _} = Core.create_emergency_route(p, %{number: "100", trunk_id: trunk.id}, @actor)

      {:ok, _} =
        Core.create_location(
          scope,
          %{name: "HQ", country: "IL", city: "Haifa", street: "Herzl", is_default: true},
          @actor
        )

      Cache.clear()

      device = %{
        "variable_sip_h_X-QPBX-Source" => "device",
        "variable_sip_h_X-QPBX-Tenant" => t.id,
        "variable_sip_h_X-QPBX-Auth-User" => "101-desk",
        "Caller-Destination-Number" => "100"
      }

      park(fs, "em-1", device)
      assert %{app: "set", arg: "sip_multipart=" <> part} = recv_sendmsg(fs, "em-1")
      assert %{app: "set", arg: "call_timeout=60"} = recv_sendmsg(fs, "em-1")
      assert %{app: "bridge", arg: dial} = recv_sendmsg(fs, "em-1")

      assert "application/pidf+xml:~Content-ID: <location-em-1@qpbx>\r\n\r\n<?xml" <> _ = part
      assert part =~ "<ca:A3>Haifa</ca:A3><ca:RD>Herzl</ca:RD>" and part =~ "<ca:NAM>HQ</ca:NAM>"
      # No number to call back: the caller is the call itself, never the emergency number.
      assert part =~ ~s(entity="urn:uuid:em-1")
      assert dial =~ "sip_h_Geolocation=<cid:location-em-1@qpbx>"
      assert dial =~ "sip_h_Geolocation-Routing=yes" and dial =~ "sofia/qpbx/100@192.0.2.70"

      # Set to send none: the part cleared (even one the phone sent), no headers.
      {:ok, _} = Core.update_trunk(p, trunk, %{emergency_location: "none"}, @actor)
      Cache.clear()
      park(fs, "em-2", device)
      assert %{app: "unset", arg: "sip_multipart"} = recv_sendmsg(fs, "em-2")
      assert %{app: "set", arg: "call_timeout=60"} = recv_sendmsg(fs, "em-2")
      assert %{app: "bridge", arg: dial} = recv_sendmsg(fs, "em-2")
      refute dial =~ "Geolocation"
    end

    test "a queue: the caller waits with music; offered to agents in turn (longest idle); answered, then abandoned and overflow",
         %{fs: fs, tenant: t} do
      start_supervised!(QPBX.Telephony.Queues)
      QPBX.Events.subscribe(QPBX.Events.QueueEvent)
      scope = Core.scope_for(user_fixture(t, "tenant_admin"))
      exts = Map.new(Core.list_extensions(scope), &{&1.number, &1})
      {:ok, e103} = Core.create_extension(scope, %{number: "103", name: "Support"}, @actor)
      {:ok, _, _} = Core.add_device(scope, e103, %{label: "desk", kind: "desk_phone"}, @actor)

      {:ok, q} =
        Core.create_queue(
          scope,
          %{
            name: "Support",
            number: "600",
            members: [%{extension_id: exts["102"].id}, %{extension_id: e103.id}],
            overflow_type: "hangup"
          },
          @actor
        )

      Cache.clear()

      join = fn uuid ->
        park(fs, uuid, %{
          "variable_sip_h_X-QPBX-Source" => "device",
          "variable_sip_h_X-QPBX-Tenant" => t.id,
          "variable_sip_h_X-QPBX-Auth-User" => "101-desk",
          "Caller-Destination-Number" => "600",
          "Caller-Caller-ID-Number" => "101-desk"
        })

        # Answered, then the music (none set: ringing) while it waits.
        assert %{app: "answer"} = recv_sendmsg(fs, uuid)
        assert %{app: "sleep", event_uuid: id} = recv_sendmsg(fs, uuid)
        assert_receive {:event, %QPBX.Events.QueueEvent{type: "joined", call_id: ^uuid}}

        # Answered: in the queue, with the music; not offered before (that would drop the answer).
        event(fs, %{
          "Event-Name" => "CHANNEL_EXECUTE_COMPLETE",
          "Unique-ID" => uuid,
          "Application" => "sleep",
          "Application-UUID" => id
        })

        assert %{app: "playback", arg: "tone_stream://" <> _} = recv_sendmsg(fs, uuid)
      end

      api_ok = fn expected ->
        assert recv_command(fs, Process.delete(:fs_rest) || "") == expected
        send_frame(fs, "Content-Type: api/response\nContent-Length: 3\n\n+OK")
      end

      offered = fn uuid ->
        api_ok.("api uuid_break #{uuid} all")
        assert %{app: "set", arg: "call_timeout=15"} = recv_sendmsg(fs, uuid)
        assert %{app: "bridge", arg: dial, event_uuid: id} = recv_sendmsg(fs, uuid)
        {dial, id}
      end

      [q1, q2, q3] = for _ <- 1..3, do: Ecto.UUID.generate()
      join.(q1)
      # Both idle: the first in the queue's order rings first.
      {dial, id} = offered.(q1)
      assert dial =~ "102-desk@" and not (dial =~ "103-desk@")
      complete(fs, q1, id, "NO_ANSWER")
      assert %{app: "playback"} = recv_sendmsg(fs, q1)

      # Not answered: 102 goes to the back; 3 seconds later, 103.
      {dial, id} = offered.(q1)
      assert dial =~ "103-desk@"

      event(fs, %{
        "Event-Name" => "CHANNEL_BRIDGE",
        "Unique-ID" => q1,
        "Other-Leg-Unique-ID" => "agent-leg"
      })

      assert recv_command(fs, Process.delete(:fs_rest) || "") ==
               "api uuid_getvar agent-leg qpbx_callee"

      send_frame(fs, "Content-Type: api/response\nContent-Length: 3\n\n103")
      e103_id = e103.id

      assert_receive {:event,
                      %QPBX.Events.QueueEvent{type: "answered", agent_extension_id: ^e103_id}}

      complete(fs, q1, id, "SUCCESS")
      assert %{command: "hangup"} = recv_sendmsg(fs, q1)

      event(fs, %{
        "Event-Name" => "CHANNEL_HANGUP_COMPLETE",
        "Unique-ID" => q1,
        "Hangup-Cause" => "NORMAL_CLEARING"
      })

      # A caller who hangs up while an agent rings (103 is resting after its call): abandoned.
      join.(q2)
      {dial, _id} = offered.(q2)
      assert dial =~ "102-desk@"

      event(fs, %{
        "Event-Name" => "CHANNEL_HANGUP_COMPLETE",
        "Unique-ID" => q2,
        "Hangup-Cause" => "NORMAL_CLEARING"
      })

      assert_receive {:event, %QPBX.Events.QueueEvent{type: "abandoned", call_id: ^q2}}

      # The position falls due while 102 rings: said once that offer has failed.
      {:ok, _} = Core.update_queue(scope, q, %{announce_seconds: 600}, @actor)
      Cache.clear()
      join.(q3)
      {_dial, id} = offered.(q3)
      [{pid, _}] = Registry.lookup(QPBX.Telephony.Registry, q3)
      wait_until(fn -> :sys.get_state(pid).queue.due end)
      complete(fs, q3, id, "NO_ANSWER")

      assert %{app: "playback", arg: "file_string://silence_stream://400!" <> _} =
               recv_sendmsg(fs, q3)

      assert %{app: "say", arg: "en number pronounced 1"} = recv_sendmsg(fs, q3)
      assert %{app: "playback", arg: "ivr/ivr-in_line.wav"} = recv_sendmsg(fs, q3)
      # One call ended before (103's), a moment long, and a rest of 10 seconds: under a minute.
      assert %{app: "playback", arg: said} = recv_sendmsg(fs, q3)
      assert said =~ "estimated_hold_time.wav!ivr/ivr-less_than.wav"
      assert %{app: "say"} = recv_sendmsg(fs, q3)
      assert %{app: "playback", arg: "time/minute.wav", event_uuid: id} = recv_sendmsg(fs, q3)

      # The next offer, 3 seconds later, waits for the sentence to end; then the music, and 102.
      wait_until(fn -> :sys.get_state(pid).queue.held end)
      complete(fs, q3, id, "NONE")
      assert %{app: "playback", arg: "tone_stream://" <> _} = recv_sendmsg(fs, q3)
      {dial, _id} = offered.(q3)
      assert dial =~ "102-desk@"

      # Waited the longest, while 102 rings: its overflow destination (here: hang up).
      send(pid, :queue_timeout)
      api_ok.("api uuid_break #{q3} all")
      assert_receive {:event, %QPBX.Events.QueueEvent{type: "overflow", call_id: ^q3}}

      rows =
        QPBX.Repo.all(
          from c in QPBX.Telephony.QueueCall,
            where: c.queue_id == ^q.id,
            order_by: c.joined_at,
            select: {c.outcome, c.agent_extension_id, c.missed, c.wrapup_seconds}
        )

      # 102 rang first and did not answer; 103 took the call and rests 10 seconds (the default).
      # Hanging up, or waiting too long, while a phone rings is not a call its agent missed.
      assert rows == [
               {"answered", e103.id, [exts["102"].id], 10},
               {"abandoned", nil, [], nil},
               {"overflow", nil, [exts["102"].id], nil}
             ]
    end

    test "a queue callback (#53): asked for while waiting, called back in turn, put through to the agent kept; not answered, given up",
         %{fs: fs, tenant: tenant} do
      %{scope: scope} = reach_fixture(tenant)
      reseller = reseller_of(tenant)
      start_supervised!(QPBX.Telephony.Queues)
      start_supervised!({Task.Supervisor, name: Callbacks.Turns})
      QPBX.Events.subscribe(QPBX.Events.QueueEvent)
      exts = Map.new(Core.list_extensions(scope), &{&1.number, &1})
      e102 = exts["102"].id

      {:ok, q} =
        Core.create_queue(
          scope,
          %{
            name: "Support",
            number: "600",
            members: [%{extension_id: e102}],
            callback_enabled: true,
            wrapup_seconds: 0,
            callback_key: "5",
            callback_other_number: true,
            callback_tries: 1
          },
          @actor
        )

      did = Enum.find(Core.list_dids(scope), &(&1.number == "+97239990003"))
      to_queue = %{destination_type: "queue", destination_id: q.id}
      {:ok, _} = Core.set_did_destination(scope, did, to_queue, @actor)
      {:ok, _} = Core.set_agent_status(scope, e102, %{status: "logged_out"}, @actor)
      Cache.clear()
      [%{id: trunk_id} | _] = Core.list_trunks(%Core.Scope{kind: :platform})

      done = fn uuid, app_uuid, vars ->
        event(
          fs,
          Map.merge(
            %{
              "Event-Name" => "CHANNEL_EXECUTE_COMPLETE",
              "Unique-ID" => uuid,
              "Application-UUID" => app_uuid
            },
            vars
          )
        )
      end

      hung_up = fn uuid ->
        event(fs, %{
          "Event-Name" => "CHANNEL_HANGUP_COMPLETE",
          "Unique-ID" => uuid,
          "Hangup-Cause" => "NORMAL_CLEARING"
        })
      end

      broken = fn uuid ->
        assert recv_command(fs, Process.delete(:fs_rest) || "") == "api uuid_break #{uuid} all"
        send_frame(fs, "Content-Type: api/response\nContent-Length: 3\n\n+OK")
      end

      # Waits, is offered a callback, and asks for it on a number typed.
      ask = fn uuid, typed ->
        park(fs, uuid, %{
          "variable_sip_h_X-QPBX-Source" => "trunk",
          "variable_sip_h_X-QPBX-Trunk" => trunk_id,
          "Caller-Destination-Number" => "+97239990003",
          "Caller-Caller-ID-Number" => "0521234567"
        })

        assert %{event_uuid: id} = until_app(fs, uuid, "sleep")
        done.(uuid, id, %{})
        assert %{arg: "tone_stream://" <> _} = until_app(fs, uuid, "playback")
        [{pid, _}] = Registry.lookup(QPBX.Telephony.Registry, uuid)

        # Before it is offered the key does nothing.
        event(fs, %{"Event-Name" => "DTMF", "Unique-ID" => uuid, "DTMF-Digit" => "5"})
        send(pid, :queue_callback)
        broken.(uuid)
        assert %{app: "playback", arg: offer} = recv_sendmsg(fs, uuid)
        assert offer =~ "ivr-callback_offer.wav!digits/5.wav"

        event(fs, %{"Event-Name" => "DTMF", "Unique-ID" => uuid, "DTMF-Digit" => "5"})
        broken.(uuid)
        assert %{app: "play_and_get_digits", arg: said, event_uuid: id} = recv_sendmsg(fs, uuid)
        # Their own number, read back.
        assert said =~ "callback_number.wav!digits/0.wav!digits/5.wav!digits/2.wav!digits/1.wav"
        assert said =~ "callback_confirm.wav!ivr/ivr-callback_other.wav"
        done.(uuid, id, %{"variable_qpbx_callback_key" => "2"})

        # One the company may not call is refused, and asked again.
        assert %{app: "play_and_get_digits", event_uuid: id} = recv_sendmsg(fs, uuid)
        done.(uuid, id, %{"variable_qpbx_callback_number" => "0015551234567"})
        assert %{app: "playback", arg: "ivr/ivr-callback_refused.wav"} = recv_sendmsg(fs, uuid)
        assert %{app: "play_and_get_digits", event_uuid: id} = recv_sendmsg(fs, uuid)
        done.(uuid, id, %{"variable_qpbx_callback_number" => typed})
        assert %{app: "play_and_get_digits", event_uuid: id} = recv_sendmsg(fs, uuid)
        done.(uuid, id, %{"variable_qpbx_callback_key" => "1"})
        assert %{arg: "ivr/ivr-callback_done.wav"} = until_app(fs, uuid, "playback")
        assert %{app: "hangup"} = recv_sendmsg(fs, uuid)
        hung_up.(uuid)
      end

      u1 = Ecto.UUID.generate()
      ask.(u1, "0541112233")

      assert_receive {:event,
                      %{
                        type: "callback_requested",
                        call_id: ^u1,
                        callback_number: "+972541112233"
                      }}

      refute_receive {:event, %{type: "abandoned"}}, 100

      # No agent: it waits, with a place in the queue.
      Callbacks.Scheduler.tick()

      wait_until(fn -> QPBX.Telephony.Queues.status(q.id).waiting == 1 end)
      assert %{waiting: 0, callbacks: [live]} = QPBX.Telephony.queue_live(scope, q.id)
      assert %{number: "+972541112233", tried: 0, calling: false} = live

      {:ok, _} = Core.set_agent_status(scope, e102, %{status: "available"}, @actor)
      Cache.clear()
      send(QPBX.Telephony.Queues, :tick)
      {cmd, uuid} = reach_try(fs)
      assert cmd =~ "sofia/qpbx/+972541112233@192.0.2.91" and cmd =~ "originate_timeout=30"
      assert cmd =~ "qpbx_note='Queue callback',"
      # The number they had called.
      assert cmd =~ "origination_caller_id_number=+97239990003"
      assert %{callbacks: [%{calling: true, tried: 1}]} = QPBX.Telephony.queue_live(scope, q.id)

      park(fs, uuid, reach_vars(cmd))
      reach_result(fs, cmd, "+OK #{uuid}")
      %{event_uuid: id} = until_app(fs, uuid, "playback")
      assert %{waiting: 1, callbacks: []} = QPBX.Telephony.queue_live(scope, q.id)
      # One call, though two processes have it.
      assert lines(tenant, reseller) == {1, 1, 1}
      done.(uuid, id, %{})
      # The words over, the agent kept for them rings.
      assert %{app: "playback", arg: "tone_stream://" <> _} = recv_sendmsg(fs, uuid)
      broken.(uuid)
      assert %{arg: dial} = until_app(fs, uuid, "bridge")
      assert dial =~ "102-desk@" and dial =~ "0541112233"

      event(fs, %{
        "Event-Name" => "CHANNEL_BRIDGE",
        "Unique-ID" => uuid,
        "Other-Leg-Unique-ID" => "agent-leg"
      })

      assert recv_command(fs, Process.delete(:fs_rest) || "") =~ "uuid_getvar agent-leg"
      send_frame(fs, "Content-Type: api/response\nContent-Length: 3\n\n102")

      assert_receive {:event,
                      %{type: "callback_answered", call_id: ^uuid, agent_extension_id: ^e102}}

      hung_up.(uuid)
      wait_until(fn -> Registry.lookup(QPBX.Telephony.Registry, uuid) == [] end)
      wait_until(fn -> lines(tenant, reseller) == {0, 0, 0} end)

      # The next one is not answered: one try only, so it is given up.
      {:ok, _} = Core.set_agent_status(scope, e102, %{status: "logged_out"}, @actor)
      Cache.clear()
      u2 = Ecto.UUID.generate()
      ask.(u2, "0541112233")
      assert_receive {:event, %{type: "callback_requested", call_id: ^u2}}
      {:ok, _} = Core.set_agent_status(scope, e102, %{status: "available"}, @actor)
      Cache.clear()
      Callbacks.Scheduler.tick()
      {cmd, _} = reach_try(fs)
      reach_result(fs, cmd, "-ERR NO_ANSWER")

      assert_receive {:event, %{type: "callback_failed", reason: "no_answer", call_id: ^u2}},
                     2_000

      rows =
        QPBX.Repo.all(
          from c in QPBX.Telephony.QueueCall,
            where: c.queue_id == ^q.id,
            order_by: c.joined_at,
            select: {c.outcome, c.callback_status, c.agent_extension_id, c.callback_tried}
        )

      assert rows == [
               {"callback_requested", "answered", e102, 1},
               {"callback_requested", "failed", nil, 1}
             ]
    end

    test "a media server down past the limit: its calls end", %{fs: fs, tenant: t} do
      QPBX.Events.subscribe(QPBX.Events.CallEvent)
      park_to_102(fs, "lost-1", t)
      :gen_tcp.close(fs)
      assert_receive {:event, %QPBX.Events.CallEvent{type: "ended", call_id: "lost-1"}}, 2_000
    end

    test "a media server back in time: the calls it still has go on, the others end",
         %{fs: fs, tenant: t, listen: listen} do
      QPBX.Events.subscribe(QPBX.Events.CallEvent)
      park_to_102(fs, "kept", t)
      park_to_102(fs, "gone", t)
      cfg = Application.get_env(:qpbx, QPBX.Telephony)
      Application.put_env(:qpbx, QPBX.Telephony, Keyword.put(cfg, :esl_lost_ms, 5_000))
      :gen_tcp.close(fs)
      fs = accept(listen)
      assert recv_command(fs) == "api show channels as json"
      body = Jason.encode!(%{row_count: 1, rows: [%{uuid: "kept"}]})
      send_frame(fs, "Content-Type: api/response\nContent-Length: #{byte_size(body)}\n\n#{body}")
      assert_receive {:event, %QPBX.Events.CallEvent{type: "ended", call_id: "gone"}}, 2_000
      refute_receive {:event, %QPBX.Events.CallEvent{type: "ended", call_id: "kept"}}, 500
      assert Connection.host_of("kept") == "127.0.0.1"
    end

    test "a parked call from a phone is bridged; busy follows the forward-on-busy; answered ends it",
         %{fs: fs, tenant: t} do
      QPBX.Events.subscribe(QPBX.Events.CallState)

      park(fs, "call-1", %{
        "variable_sip_h_X-QPBX-Source" => "device",
        "variable_sip_h_X-QPBX-Tenant" => t.id,
        "variable_sip_h_X-QPBX-Auth-User" => "101-desk",
        "Caller-Destination-Number" => "102",
        "Caller-Caller-ID-Number" => "101-desk"
      })

      assert %{app: "set", arg: "call_timeout=20"} = recv_sendmsg(fs, "call-1")
      assert %{app: "bridge", arg: dial, event_uuid: id} = recv_sendmsg(fs, "call-1")
      assert dial =~ "sofia/qpbx/102-desk@#{t.sip_domain}"

      # Busy: forwarded to 101.
      complete(fs, "call-1", id, "USER_BUSY")
      assert %{app: "set"} = recv_sendmsg(fs, "call-1")
      assert %{app: "bridge", arg: dial, event_uuid: id2} = recv_sendmsg(fs, "call-1")
      assert dial =~ "sofia/qpbx/101-desk@"

      # Connected (CHANNEL_BRIDGE): 101 is on a call from now on, not only after it ends.
      event(fs, %{"Event-Name" => "CHANNEL_BRIDGE", "Unique-ID" => "call-1"})

      e101 =
        Enum.find(
          Core.list_extensions(
            Core.scope_for(hd(Core.list_users(%Core.Scope{kind: :platform}, t)))
          ),
          &(&1.number == "101")
        )

      wait_until(fn -> MapSet.member?(QPBX.Telephony.Calls.in_use(), e101.id) end)

      complete(fs, "call-1", id2, "SUCCESS")
      assert %{command: "hangup", cause: "NORMAL_CLEARING"} = recv_sendmsg(fs, "call-1")
      event(fs, %{"Event-Name" => "CHANNEL_HANGUP_COMPLETE", "Unique-ID" => "call-1"})
      wait_until(fn -> Registry.lookup(QPBX.Telephony.Registry, "call-1") == [] end)

      # Busy lamps: 101 (calling) early, 102 rang then went off (busy), 101's device rang
      # (forward on busy: 101 itself), connected, then everything off.
      states = collect_states()
      assert {"101", "initiator", "early"} in states
      assert {"102", "recipient", "early"} in states

      # The lamp names the caller by extension, not by its device login.
      assert "101" in Process.get(:peers_of_102)

      assert {"102", "recipient", "terminated"} in states
      assert {"101", "recipient", "confirmed"} in states
      assert states |> List.last() |> elem(2) == "terminated"
    end

    test "the path a call took: the number, the time condition's branch, who was rung and what came of it, the transfer",
         %{fs: fs, tenant: t} do
      scope = Core.scope_for(user_fixture(t, "tenant_admin"))
      [e102] = for %{number: "102"} = e <- Core.list_extensions(scope), do: e

      {:ok, tc} =
        Core.create_time_condition(
          scope,
          %{name: "Office", override: "open", open_type: "extension", open_id: e102.id},
          @actor
        )

      p = %Core.Scope{kind: :platform}
      addresses = [%{host: "192.0.2.63"}]

      {:ok, trunk} =
        Core.create_trunk(p, %{name: "In", auth_mode: "ip", addresses: addresses}, @actor)

      attrs = %{number: "+97239990006", trunk_id: trunk.id, tenant_id: t.id}
      {:ok, did} = Core.create_did(p, attrs, @actor)
      did = Core.get_did!(scope, did.id)
      to = %{destination_type: "time_condition", destination_id: tc.id}
      {:ok, _} = Core.set_did_destination(scope, did, to, @actor)
      Cache.clear()
      uuid = Ecto.UUID.generate()

      park(fs, uuid, %{
        "variable_sip_h_X-QPBX-Source" => "trunk",
        "variable_sip_h_X-QPBX-Trunk" => did.trunk_id,
        "Caller-Destination-Number" => did.number,
        "Caller-Caller-ID-Number" => "0521112222"
      })

      assert %{app: "set"} = recv_sendmsg(fs, uuid)
      assert %{app: "bridge", event_uuid: id} = recv_sendmsg(fs, uuid)
      # Busy: 102 forwards to 101, who answers and transfers the caller to 102.
      complete(fs, uuid, id, "USER_BUSY")
      assert %{app: "set"} = recv_sendmsg(fs, uuid)
      assert %{app: "bridge", event_uuid: id} = recv_sendmsg(fs, uuid)
      event(fs, %{"Event-Name" => "CHANNEL_BRIDGE", "Unique-ID" => uuid})

      event(fs, %{
        "Event-Name" => "CHANNEL_EXECUTE_COMPLETE",
        "Unique-ID" => uuid,
        "Application-UUID" => id,
        "variable_originate_disposition" => "SUCCESS",
        "variable_transfer_history" => "1:uuid:bl_xfer:102/public/XML"
      })

      event(fs, %{
        "Event-Name" => "CHANNEL_PARK",
        "Unique-ID" => uuid,
        "variable_qpbx_call" => "true",
        "Caller-Destination-Number" => "102"
      })

      assert %{app: "set"} = recv_sendmsg(fs, uuid)
      assert %{app: "bridge"} = recv_sendmsg(fs, uuid)
      event(fs, %{"Event-Name" => "CHANNEL_HANGUP_COMPLETE", "Unique-ID" => uuid})
      wait_until(fn -> Registry.lookup(QPBX.Telephony.Registry, uuid) == [] end)

      path = QPBX.Repo.get!(QPBX.Telephony.CallPath, uuid)
      assert path.tenant_id == t.id
      number = did.number
      tc_id = tc.id

      assert [
               %{"type" => "number", "number" => ^number, "at" => _},
               %{"type" => "time_condition", "id" => ^tc_id, "result" => "open"},
               %{"type" => "ring", "numbers" => ["102"], "result" => "busy", "by" => nil},
               %{"type" => "forward", "number" => "102", "to" => "101", "reason" => "busy"},
               %{"type" => "ring", "numbers" => ["101"], "result" => "answered", "by" => "101"},
               %{"type" => "transfer", "to" => "102"},
               %{"type" => "ring", "numbers" => ["102"], "result" => "cancelled"}
             ] = path.steps
    end

    test "call events in order: started, ringing, answered, ended; an unanswered call is missed",
         %{fs: fs, tenant: t} do
      QPBX.Events.subscribe(QPBX.Events.CallEvent)

      e102 =
        Enum.find(
          Core.list_extensions(
            Core.scope_for(hd(Core.list_users(%Core.Scope{kind: :platform}, t)))
          ),
          &(&1.number == "102")
        )

      park(fs, "call-ev", %{
        "variable_sip_h_X-QPBX-Source" => "device",
        "variable_sip_h_X-QPBX-Tenant" => t.id,
        "variable_sip_h_X-QPBX-Auth-User" => "101-desk",
        "Caller-Destination-Number" => "102",
        "Caller-Caller-ID-Number" => "101-desk"
      })

      assert %{app: "set"} = recv_sendmsg(fs, "call-ev")
      assert %{app: "bridge", event_uuid: id} = recv_sendmsg(fs, "call-ev")
      event(fs, %{"Event-Name" => "CHANNEL_PROGRESS", "Unique-ID" => "call-ev"})
      # A second ringing signal (early media) is the same ringing.
      event(fs, %{"Event-Name" => "CHANNEL_PROGRESS_MEDIA", "Unique-ID" => "call-ev"})
      event(fs, %{"Event-Name" => "CHANNEL_BRIDGE", "Unique-ID" => "call-ev"})
      complete(fs, "call-ev", id, "SUCCESS")
      assert %{command: "hangup"} = recv_sendmsg(fs, "call-ev")

      event(fs, %{
        "Event-Name" => "CHANNEL_HANGUP_COMPLETE",
        "Unique-ID" => "call-ev",
        "Hangup-Cause" => "NORMAL_CLEARING",
        "variable_duration" => "12",
        "variable_billsec" => "9"
      })

      events = collect_calls()
      assert Enum.map(events, & &1.type) == ~w(started ringing answered ended)

      assert Enum.all?(
               events,
               &(&1.call_id == "call-ev" and &1.tenant_id == t.id and &1.direction == "internal")
             )

      [started, ringing, answered, ended] = events
      assert started.from == "101" and started.to == "102" and started.extension_id
      assert ringing.target == %{type: "extension", extension_id: e102.id, number: "102"}
      assert answered.target.extension_id == e102.id

      assert %{disposition: "answered", cause: "NORMAL_CLEARING", duration: 12, billsec: 9} =
               ended

      # 102 does not answer and has no mailbox: the call ends, and 102 missed it.
      park(fs, "call-miss", %{
        "variable_sip_h_X-QPBX-Source" => "device",
        "variable_sip_h_X-QPBX-Tenant" => t.id,
        "variable_sip_h_X-QPBX-Auth-User" => "101-desk",
        "Caller-Destination-Number" => "102"
      })

      assert %{app: "set"} = recv_sendmsg(fs, "call-miss")
      assert %{app: "bridge", event_uuid: id} = recv_sendmsg(fs, "call-miss")
      event(fs, %{"Event-Name" => "CHANNEL_PROGRESS", "Unique-ID" => "call-miss"})
      complete(fs, "call-miss", id, "NO_ANSWER")
      # No mailbox: the caller hears "not available" (early media), then the call is refused.
      # Whatever the caller's audio does, the call ends in 20 seconds.
      # The caller gets this call's own cause, not the failed dial's SIP code.
      assert %{app: "set", arg: "sip_ignore_remote_cause=true"} = recv_sendmsg(fs, "call-miss")
      assert %{app: "sched_hangup", arg: "+20 NO_ANSWER"} = recv_sendmsg(fs, "call-miss")
      assert %{app: "pre_answer"} = recv_sendmsg(fs, "call-miss")
      assert %{app: "sleep"} = recv_sendmsg(fs, "call-miss")

      assert %{app: "playback", arg: "voicemail/vm-not_available_no_voicemail.wav"} =
               recv_sendmsg(fs, "call-miss")

      assert %{app: "hangup", arg: "NO_ANSWER"} = recv_sendmsg(fs, "call-miss")

      event(fs, %{
        "Event-Name" => "CHANNEL_HANGUP_COMPLETE",
        "Unique-ID" => "call-miss",
        "Hangup-Cause" => "NO_ANSWER"
      })

      events = collect_calls()
      assert Enum.map(events, & &1.type) == ~w(started ringing ended missed)
      assert %{disposition: "no_answer", extension_ids: [id102]} = List.last(events)
      assert id102 == e102.id
    end

    test "click-to-call: rings the extension, then calls the target from it; live calls; hang up and transfer",
         %{fs: fs, tenant: t} do
      scope = Core.scope_for(hd(Core.list_users(%Core.Scope{kind: :platform}, t)))
      e101 = Enum.find(Core.list_extensions(scope), &(&1.number == "101"))
      QPBX.Events.subscribe(QPBX.Events.CallEvent)
      {:ok, _} = Core.save_call_settings(scope, %{click_ring_seconds: 25}, @actor)
      QPBX.Telephony.Cache.clear()

      task = Task.async(fn -> QPBX.Telephony.originate(scope, e101.id, "102", @actor) end)
      cmd = recv_command(fs, Process.delete(:fs_rest) || "")
      send_frame(fs, "Content-Type: command/reply\nReply-Text: +OK Job-UUID: j1\n\n")
      assert {:ok, call_id} = Task.await(task)

      # The extension's device rings first, showing the target; the leg carries our tags.
      assert "bgapi originate {" <> _ = cmd
      assert cmd =~ "origination_uuid=#{call_id}" and cmd =~ "originate_timeout=25"

      assert cmd =~ "qpbx_tenant=#{t.id}" and cmd =~ "qpbx_auth_user=101-desk" and
               cmd =~ "qpbx_destination=102"

      assert cmd =~ "origination_caller_id_number=102"
      assert cmd =~ "sofia/qpbx/101-desk@#{t.sip_domain}" and String.ends_with?(cmd, "&park()")

      # 101 answered: the parked leg is a call from 101 to 102, like 101 dialling it.
      event(fs, %{
        "Event-Name" => "CHANNEL_PARK",
        "Unique-ID" => call_id,
        "variable_qpbx_call" => "true",
        "variable_qpbx_source" => "device",
        "variable_qpbx_tenant" => t.id,
        "variable_qpbx_auth_user" => "101-desk",
        "variable_qpbx_destination" => "102",
        "Caller-Caller-ID-Number" => "102",
        "Caller-Destination-Number" => "101-desk"
      })

      assert %{app: "set"} = recv_sendmsg(fs, call_id)
      assert %{app: "bridge", arg: dial} = recv_sendmsg(fs, call_id)
      assert dial =~ "sofia/qpbx/102-desk@"

      assert_receive {:event,
                      %QPBX.Events.CallEvent{
                        type: "started",
                        call_id: ^call_id,
                        from: "101",
                        to: "102",
                        direction: "internal"
                      }}

      assert [%{call_id: ^call_id, from: "101", to: "102", answered: false}] =
               QPBX.Telephony.list_live_calls(scope)

      # Another tenant can neither see nor touch it.
      other = Core.scope_for(user_fixture(tenant_fixture()))
      assert QPBX.Telephony.list_live_calls(other) == []
      assert {:error, :not_found} = QPBX.Telephony.hangup_call(other, call_id, @actor)
      assert {:error, :not_found} = QPBX.Telephony.transfer_call(other, call_id, "102", @actor)

      assert {:error, :bad_target} =
               QPBX.Telephony.transfer_call(scope, call_id, "102 & reload", @actor)

      task = Task.async(fn -> QPBX.Telephony.transfer_call(scope, call_id, "*43", @actor) end)

      assert recv_command(fs, Process.delete(:fs_rest) || "") ==
               "api uuid_transfer #{call_id} *43 XML public"

      send_frame(fs, "Content-Type: api/response\nContent-Length: 3\n\n+OK")
      assert :ok = Task.await(task)

      # Ended at once (uuid_kill): a hangup message would wait behind the running bridge.
      task = Task.async(fn -> QPBX.Telephony.hangup_call(scope, call_id, @actor) end)

      assert recv_command(fs, Process.delete(:fs_rest) || "") ==
               "api uuid_kill #{call_id} NORMAL_CLEARING"

      send_frame(fs, "Content-Type: api/response\nContent-Length: 3\n\n+OK")
      assert :ok = Task.await(task)

      # Refused before anything rings.
      assert {:error, :bad_target} = QPBX.Telephony.originate(scope, e101.id, "abc", @actor)

      assert {:error, :not_found} =
               QPBX.Telephony.originate(scope, Ecto.UUID.generate(), "102", @actor)

      assert {:error, :not_found} = QPBX.Telephony.originate(other, e101.id, "102", @actor)
    end

    test "a transfer re-routes the parked channel instead of hanging up; a 302 is followed",
         %{fs: fs, tenant: t} do
      QPBX.Events.subscribe(QPBX.Events.CallEvent)

      park(fs, "call-5", %{
        "variable_sip_h_X-QPBX-Source" => "device",
        "variable_sip_h_X-QPBX-Tenant" => t.id,
        "variable_sip_h_X-QPBX-Auth-User" => "101-desk",
        "Caller-Destination-Number" => "102"
      })

      assert %{app: "set"} = recv_sendmsg(fs, "call-5")
      assert %{app: "bridge", event_uuid: id} = recv_sendmsg(fs, "call-5")

      # 102 transferred the caller (REFER): the bridge ends with a transfer in the history,
      # then FreeSWITCH parks the channel again with the new destination.
      event(fs, %{
        "Event-Name" => "CHANNEL_EXECUTE_COMPLETE",
        "Unique-ID" => "call-5",
        "Application-UUID" => id,
        "variable_originate_disposition" => "SUCCESS",
        "variable_transfer_history" => "1:uuid:bl_xfer:*43/public/XML"
      })

      event(fs, %{
        "Event-Name" => "CHANNEL_PARK",
        "Unique-ID" => "call-5",
        "variable_qpbx_call" => "true",
        "Caller-Destination-Number" => "*43"
      })

      assert %{app: "set"} = recv_sendmsg(fs, "call-5")

      assert %{app: "bridge", arg: "loopback/qpbx-echo-en/public/XML", event_uuid: id2} =
               recv_sendmsg(fs, "call-5")

      assert_receive {:event,
                      %QPBX.Events.CallEvent{type: "transferred", call_id: "call-5", to: "*43"}}

      # The echo answers 302 to 102: followed.
      event(fs, %{
        "Event-Name" => "CHANNEL_EXECUTE_COMPLETE",
        "Unique-ID" => "call-5",
        "Application-UUID" => id2,
        "variable_originate_disposition" => "REDIRECTION_TO_NEW_DESTINATION",
        "variable_sip_redirect_contact_user_0" => "102"
      })

      assert %{app: "set"} = recv_sendmsg(fs, "call-5")
      assert %{app: "bridge", arg: dial} = recv_sendmsg(fs, "call-5")
      assert dial =~ "102-desk@"
    end

    test "voicemail: an unanswered extension takes a message; *97 plays it behind the PIN",
         %{fs: fs, tenant: t} do
      user = user_fixture(t)
      scope = Core.scope_for(user)
      {:ok, e103} = Core.create_extension(scope, %{number: "103", name: "Away"}, @actor)
      {:ok, _, _} = Core.add_device(scope, e103, %{label: "desk", kind: "desk_phone"}, @actor)
      {:ok, _} = QPBX.Telephony.save_mailbox(scope, e103.id, %{pin: "4831"}, user)
      QPBX.Events.subscribe(QPBX.Events.VoicemailChanged)
      Cache.clear()

      from = fn auth, uuid, dest ->
        park(fs, uuid, %{
          "variable_sip_h_X-QPBX-Source" => "device",
          "variable_sip_h_X-QPBX-Tenant" => t.id,
          "variable_sip_h_X-QPBX-Auth-User" => auth,
          "Caller-Caller-ID-Number" => auth,
          "Caller-Destination-Number" => dest
        })
      end

      # 101 calls 103, nobody answers: greeting, tone, record.
      from.("101-desk", "vm-1", "103")
      assert %{app: "set"} = recv_sendmsg(fs, "vm-1")
      assert %{app: "bridge", event_uuid: bridge} = recv_sendmsg(fs, "vm-1")
      complete(fs, "vm-1", bridge, "NO_ANSWER")
      assert %{app: "answer"} = recv_sendmsg(fs, "vm-1")
      assert %{app: "sleep"} = recv_sendmsg(fs, "vm-1")
      assert %{app: "playback", arg: greeting} = recv_sendmsg(fs, "vm-1")

      assert greeting =~
               "vm-person.wav!digits/1.wav!digits/0.wav!digits/3.wav!voicemail/vm-not_available.wav"

      assert %{app: "playback", arg: "tone_stream://" <> _} = recv_sendmsg(fs, "vm-1")
      assert %{app: "set", arg: "playback_terminators=#"} = recv_sendmsg(fs, "vm-1")
      assert %{app: "set", arg: "record_waste_resources=65535"} = recv_sendmsg(fs, "vm-1")
      assert %{app: "record", arg: rec, event_uuid: rec_id} = recv_sendmsg(fs, "vm-1")
      [path, "180", "200", "5"] = String.split(rec)
      assert String.starts_with?(path, QPBX.Storage.temp_dir())

      # FreeSWITCH wrote the recording; the caller pressed # after 4 seconds.
      File.mkdir_p!(QPBX.Storage.temp_dir())
      File.write!(path, "ID3" <> :binary.copy(<<1>>, 300))

      event(fs, %{
        "Event-Name" => "CHANNEL_EXECUTE_COMPLETE",
        "Unique-ID" => "vm-1",
        "Application" => "record",
        "Application-UUID" => rec_id,
        "variable_record_seconds" => "4"
      })

      assert %{app: "playback", arg: "voicemail/vm-goodbye.wav"} = recv_sendmsg(fs, "vm-1")
      assert %{app: "hangup"} = recv_sendmsg(fs, "vm-1")
      event(fs, %{"Event-Name" => "CHANNEL_HANGUP_COMPLETE", "Unique-ID" => "vm-1"})
      eid = e103.id
      assert_receive {:event, %QPBX.Events.VoicemailChanged{extension_id: ^eid, new: 1}}, 2_000
      refute File.exists?(path), "the plain recording is removed once stored"
      [{v, ^eid}] = QPBX.Telephony.list_voicemails(scope)
      assert %{duration: 4, caller_number: "101", folder: "new"} = v

      # 103 dials *97: wrong PIN, then the right one; hears the message and deletes it (7).
      from.("103-desk", "vm-2", "*97")
      assert %{app: "answer"} = recv_sendmsg(fs, "vm-2")
      assert %{app: "sleep"} = recv_sendmsg(fs, "vm-2")
      assert %{app: "play_and_get_digits", event_uuid: p1, arg: arg} = recv_sendmsg(fs, "vm-2")
      assert arg =~ "qpbx_vm_pin1"

      digits = fn id, var, value, app ->
        event(fs, %{
          "Event-Name" => "CHANNEL_EXECUTE_COMPLETE",
          "Unique-ID" => "vm-2",
          "Application" => app,
          "Application-UUID" => id,
          ("variable_" <> var) => value
        })
      end

      digits.(p1, "qpbx_vm_pin1", "1111", "play_and_get_digits")
      assert %{app: "playback", arg: "voicemail/vm-fail_auth.wav"} = recv_sendmsg(fs, "vm-2")
      assert %{app: "play_and_get_digits", event_uuid: p2} = recv_sendmsg(fs, "vm-2")
      digits.(p2, "qpbx_vm_pin2", "4831", "play_and_get_digits")
      assert %{app: "playback", arg: "voicemail/vm-you_have.wav"} = recv_sendmsg(fs, "vm-2")
      assert %{app: "say", arg: "en number pronounced 1"} = recv_sendmsg(fs, "vm-2")
      assert %{app: "playback"} = recv_sendmsg(fs, "vm-2")
      # The main menu: 1 for the new messages.
      assert %{app: "play_and_get_digits", event_uuid: main} = recv_sendmsg(fs, "vm-2")
      digits.(main, "qpbx_vm_main", "1", "play_and_get_digits")
      assert %{app: "playback", arg: "voicemail/vm-message_number.wav"} = recv_sendmsg(fs, "vm-2")
      assert %{app: "say", arg: "en number pronounced 1"} = recv_sendmsg(fs, "vm-2")
      assert %{app: "playback", arg: "voicemail/vm-received.wav"} = recv_sendmsg(fs, "vm-2")
      assert %{app: "set", arg: "timezone=" <> _} = recv_sendmsg(fs, "vm-2")
      assert %{app: "say", arg: "en short_date_time pronounced " <> _} = recv_sendmsg(fs, "vm-2")
      # Who it was from (when the caller's number is known), then the message itself.
      plain =
        Stream.repeatedly(fn -> recv_sendmsg(fs, "vm-2") end)
        |> Enum.find_value(fn %{arg: a} -> String.ends_with?(a, ".mp3") && a end)

      assert File.read!(plain) == "ID3" <> :binary.copy(<<1>>, 300)
      assert %{app: "play_and_get_digits", event_uuid: k0} = recv_sendmsg(fs, "vm-2")
      digits.(k0, "qpbx_vm_key0", "7", "play_and_get_digits")
      assert %{app: "playback", arg: "voicemail/vm-deleted.wav"} = recv_sendmsg(fs, "vm-2")

      assert %{app: "playback", arg: "voicemail/vm-no_more_messages.wav"} =
               recv_sendmsg(fs, "vm-2")

      refute File.exists?(plain), "the decrypted copy is removed after it played"

      assert_receive {:event,
                      %QPBX.Events.VoicemailChanged{extension_id: ^eid, new: 0, saved: 0}},
                     2_000

      assert QPBX.Telephony.list_voicemails(scope) == []

      # After "no more messages", back to the main menu; the caller hangs up there.
      assert %{app: "play_and_get_digits"} = recv_sendmsg(fs, "vm-2")
      event(fs, %{"Event-Name" => "CHANNEL_HANGUP_COMPLETE", "Unique-ID" => "vm-2"})

      # 101 has no mailbox: *97 answers and says so (a refusal showed as "404 Not Found").
      from.("101-desk", "vm-3", "*97")
      assert %{app: "sched_hangup"} = recv_sendmsg(fs, "vm-3")
      assert %{app: "answer"} = recv_sendmsg(fs, "vm-3")
      assert %{app: "sleep"} = recv_sendmsg(fs, "vm-3")

      assert %{
               app: "playback",
               arg: "file_string://ivr/ivr-this_feature.wav!voicemail/vm-not_available.wav"
             } =
               recv_sendmsg(fs, "vm-3")

      assert %{app: "hangup", arg: "NORMAL_CLEARING"} = recv_sendmsg(fs, "vm-3")
    end

    test "a dial rule with PINs: the right one lets the call out, audited by whose; a wrong one refuses it (#88)",
         %{fs: fs} do
      t = tenant_fixture()
      scope = Core.scope_for(user_fixture(t))
      {:ok, e} = Core.create_extension(scope, %{number: "101", name: "A"}, @actor)
      {:ok, _, _} = Core.add_device(scope, e, %{label: "desk", kind: "desk_phone"}, @actor)

      {:ok, rule} =
        Core.create_dial_rule(
          scope,
          %{pattern: "+.", action: "allow", name: "Out", pins: [%{name: "Dana", pin: "4831"}]},
          @actor
        )

      {:ok, trunk} =
        Core.create_trunk(
          Core.scope_for(platform_admin_fixture()),
          %{name: "A", auth_mode: "ip", addresses: [%{host: "192.0.2.99"}]},
          @actor
        )

      {:ok, _} =
        Core.create_route(
          scope,
          %{name: "IL", prefixes: ["+972"], destination_class: "local", trunk_ids: [trunk.id]},
          @actor
        )

      Cache.clear()

      device = %{
        "variable_sip_h_X-QPBX-Source" => "device",
        "variable_sip_h_X-QPBX-Tenant" => t.id,
        "variable_sip_h_X-QPBX-Auth-User" => "101-desk",
        "Caller-Destination-Number" => "0501234567"
      }

      # One call to its end, then the other: their commands would mix.
      type_pin = fn uuid, typed ->
        park(fs, uuid, device)
        assert %{app: "answer"} = recv_sendmsg(fs, uuid)
        assert %{app: "sleep"} = recv_sendmsg(fs, uuid)
        assert %{app: "play_and_get_digits", arg: ask, event_uuid: id} = recv_sendmsg(fs, uuid)
        assert ask =~ "qpbx_dial_pin"

        event(fs, %{
          "Event-Name" => "CHANNEL_EXECUTE_COMPLETE",
          "Unique-ID" => uuid,
          "Application-UUID" => id,
          "variable_qpbx_dial_pin" => typed
        })
      end

      type_pin.("pin-1", "4831")
      assert %{app: "set"} = recv_sendmsg(fs, "pin-1")
      assert %{app: "bridge", arg: dial} = recv_sendmsg(fs, "pin-1")
      assert dial =~ "+972501234567"

      # Refused as the rule would: told, then hung up.
      type_pin.("pin-2", "1111")
      assert %{app: "set", arg: "sip_ignore_remote_cause=true"} = recv_sendmsg(fs, "pin-2")

      logs = Repo.all(from l in QPBX.Core.AuditLog, where: l.tenant_id == ^t.id)

      assert %{changes: %{"pin_of" => "Dana", "rule_id" => rule_id}} =
               Enum.find(logs, &(&1.action == "dial_rule.pin_used"))

      assert rule_id == rule.id
      assert Enum.any?(logs, &(&1.action == "call.blocked"))
      # The PIN's name only; as a whole value, since a random id may hold the same digits.
      assert %{changes: %{"pins" => [%{"name" => "Dana"} = pin]}} =
               Enum.find(logs, &(&1.action == "dial_rule.create"))

      assert Map.keys(pin) == ["name"]
      refute Enum.any?(logs, &(inspect(&1.changes) =~ ~s("4831")))
    end

    test "call admission: a barred class is hung up; an allowed call is cut off when its minutes run out",
         %{fs: fs} do
      plan = plan_fixture(%{allowed_destination_classes: ["local"], minutes_local_per_hour: 5})
      t = tenant_fixture(plan_id: plan.id)
      scope = Core.scope_for(user_fixture(t))
      allow_outside(scope)
      {:ok, e} = Core.create_extension(scope, %{number: "101", name: "A"}, @actor)
      {:ok, _, _} = Core.add_device(scope, e, %{label: "desk", kind: "desk_phone"}, @actor)
      platform = Core.scope_for(platform_admin_fixture())

      {:ok, trunk} =
        Core.create_trunk(
          platform,
          %{name: "A", auth_mode: "ip", addresses: [%{host: "192.0.2.99"}]},
          @actor
        )

      {:ok, _} = Core.create_number_class(platform, %{prefix: "+9725", class: "mobile"}, @actor)

      {:ok, _} =
        Core.create_route(
          scope,
          %{name: "IL", prefixes: ["+972"], destination_class: "local", trunk_ids: [trunk.id]},
          @actor
        )

      Cache.clear()

      device = %{
        "variable_sip_h_X-QPBX-Source" => "device",
        "variable_sip_h_X-QPBX-Tenant" => t.id,
        "variable_sip_h_X-QPBX-Auth-User" => "101-desk"
      }

      park(fs, "call-6", Map.put(device, "Caller-Destination-Number", "0501234567"))
      assert %{command: "hangup", cause: "OUTGOING_CALL_BARRED"} = recv_sendmsg(fs, "call-6")

      park(fs, "call-7", Map.put(device, "Caller-Destination-Number", "02-765-4321"))
      assert %{app: "set"} = recv_sendmsg(fs, "call-7")
      assert %{app: "bridge", arg: dial, event_uuid: id} = recv_sendmsg(fs, "call-7")

      # Tagged for its CDR: tenant, caller extension, dialed number; outbound once a carrier is dialed.
      tags = Process.get(:cdr_tags)
      assert "export qpbx_tenant=#{t.id}" in tags and "export qpbx_caller=101" in tags

      assert "set qpbx_destination=02-765-4321" in tags or
               "set qpbx_destination=027654321" in tags

      assert "export qpbx_direction=internal" in tags and "set qpbx_direction=outbound" in tags
      assert dial =~ "qpbx_direction=outbound" and dial =~ "qpbx_trunk_id=#{trunk.id}"
      assert dial =~ ",execute_on_answer='sched_hangup +300 ALLOTTED_TIMEOUT',qpbx_class=local,"
      # The request line names the carrier; Kamailio is reached through sip_route_uri.
      assert dial =~ "sip_route_uri=sip:127.0.0.1:5060]sofia/qpbx/+97227654321@192.0.2.99"

      # Talk time is recorded when the carrier call ends.
      event(fs, %{"Event-Name" => "CHANNEL_BRIDGE", "Unique-ID" => "call-7"})
      Process.sleep(1_100)
      complete(fs, "call-7", id, "SUCCESS")
      assert %{command: "hangup"} = recv_sendmsg(fs, "call-7")
      assert %{"local" => %{hour: secs}} = Usage.used(t.id, t.timezone)
      assert secs >= 1

      # A phone and an outside number rung together: minutes and their cap only for the carrier.
      {:ok, e2} = Core.create_extension(scope, %{number: "102", name: "B"}, @actor)
      {:ok, _, _} = Core.add_device(scope, e2, %{label: "desk", kind: "desk_phone"}, @actor)

      members = [
        %{type: "extension", extension_id: e2.id},
        %{type: "external", number: "+97227654321"}
      ]

      {:ok, _} =
        Core.create_ring_group(scope, %{name: "G", number: "600", members: members}, @actor)

      Cache.clear()

      talk = fn uuid, answered_by ->
        park(fs, uuid, Map.put(device, "Caller-Destination-Number", "600"))
        assert %{app: "set"} = recv_sendmsg(fs, uuid)
        assert %{app: "bridge", arg: dial, event_uuid: id} = recv_sendmsg(fs, uuid)
        [_, phone] = Regex.run(~r/\[([^\]]*)\]sofia\/qpbx\/102/, dial)
        assert dial =~ "sched_hangup" and not (phone =~ "sched_hangup")
        refute dial =~ ~r/\{[^}]*sched_hangup/

        bridge = %{"Event-Name" => "CHANNEL_BRIDGE", "Unique-ID" => uuid}
        event(fs, Map.put(bridge, "Other-Leg-Unique-ID", "far"))

        assert recv_command(fs, Process.delete(:fs_rest) || "") ==
                 "api uuid_getvar far qpbx_callee"

        length = "Content-Length: #{byte_size(answered_by)}"
        send_frame(fs, "Content-Type: api/response\n#{length}\n\n#{answered_by}")
        Process.sleep(1_100)
        slots = QPBX.Telephony.Admission.count({:out, t.id})
        complete(fs, uuid, id, "SUCCESS")
        assert %{command: "hangup"} = recv_sendmsg(fs, uuid)
        %{"local" => %{hour: now}} = Usage.used(t.id, t.timezone)
        {now, slots}
      end

      assert talk.("call-8", "102") == {secs, 0}
      assert {more, 1} = talk.("call-9", "+97227654321")
      assert more > secs

      # The minutes used up: the group's phone still rings, without the outside number.
      Usage.add(t.id, "local", 300, DateTime.utc_now())
      Process.delete(:cdr_tags)
      park(fs, "call-10", Map.put(device, "Caller-Destination-Number", "600"))
      assert %{app: "set", arg: "call_timeout=" <> _} = recv_sendmsg(fs, "call-10")
      assert %{app: "bridge", arg: dial} = recv_sendmsg(fs, "call-10")
      assert dial =~ "102-desk@" and not (dial =~ "+97227654321")
      refute "set qpbx_direction=outbound" in Process.get(:cdr_tags, [])
    end

    test "a call nobody can route is hung up with its cause; calls not parked by us are left alone",
         %{fs: fs, tenant: t} do
      park(fs, "other", %{"variable_qpbx_call" => "false"})

      park(fs, "call-2", %{
        "variable_sip_h_X-QPBX-Source" => "device",
        "variable_sip_h_X-QPBX-Tenant" => t.id,
        "variable_sip_h_X-QPBX-Auth-User" => "999-ghost",
        "Caller-Destination-Number" => "102"
      })

      assert %{command: "hangup", cause: "CALL_REJECTED"} = recv_sendmsg(fs, "call-2")
      # Taken first: the dialplan's 30 s hangup cancelled.
      assert Process.get(:taken) == ["sched_cancel"]
    end

    test "a carrier call to a fax box: answered, received with rxfax, handed to QPBX.Fax; no fax in the plan: refused",
         %{fs: fs, tenant: tenant} do
      scope = Core.scope_for(user_fixture(tenant, "tenant_admin"))
      {:ok, box} = Core.create_fax_box(scope, %{name: "Accounts"}, @actor)
      p = %Core.Scope{kind: :platform}

      {:ok, trunk} =
        Core.create_trunk(
          p,
          %{name: "F", auth_mode: "ip", addresses: [%{host: "192.0.2.81"}]},
          @actor
        )

      {:ok, did} =
        Core.create_did(
          p,
          %{number: "+97239990002", trunk_id: trunk.id, tenant_id: tenant.id},
          @actor
        )

      {:ok, _} =
        Core.set_did_destination(
          scope,
          Core.get_did!(scope, did.id),
          %{destination_type: "fax_box", destination_id: box.id},
          @actor
        )

      carrier_call = fn uuid ->
        park(fs, uuid, %{
          "variable_sip_h_X-QPBX-Source" => "trunk",
          "variable_sip_h_X-QPBX-Trunk" => trunk.id,
          "Caller-Destination-Number" => "+97239990002",
          "Caller-Caller-ID-Number" => "+97221234567",
          "variable_sip_call_id" => "fax-#{uuid}"
        })
      end

      # The plan has no fax.
      carrier_call.("fax-0")
      assert %{command: "hangup", cause: "FACILITY_NOT_SUBSCRIBED"} = recv_sendmsg(fs, "fax-0")

      {:ok, _} =
        Core.update_plan(Core.get_plan!(tenant.plan_id), %{features: %{"fax" => true}}, @actor)

      Cache.clear()
      carrier_call.("fax-1")
      assert %{app: "answer"} = recv_sendmsg(fs, "fax-1")
      assert %{app: "set", arg: "fax_enable_t38=true"} = recv_sendmsg(fs, "fax-1")
      # The trunk's fax settings (mode t38 by default: T.38 asked for; ECM on).
      assert %{app: "set", arg: "fax_enable_t38_request=true"} = recv_sendmsg(fs, "fax-1")
      assert %{app: "set", arg: "fax_use_ecm=true"} = recv_sendmsg(fs, "fax-1")
      assert %{app: "set", arg: "fax_ident=+97239990002"} = recv_sendmsg(fs, "fax-1")
      assert %{app: "rxfax", arg: path, event_uuid: id} = recv_sendmsg(fs, "fax-1")
      assert path =~ ~r/fax-.*\.tif$/

      event(fs, %{
        "Event-Name" => "CHANNEL_EXECUTE_COMPLETE",
        "Unique-ID" => "fax-1",
        "Application" => "rxfax",
        "Application-UUID" => id,
        "variable_fax_success" => "1",
        "variable_fax_result_text" => "OK",
        "variable_fax_document_transferred_pages" => "2",
        "variable_fax_remote_station_id" => "ACME"
      })

      assert %{command: "hangup", cause: "NORMAL_CLEARING"} = recv_sendmsg(fs, "fax-1")

      assert_enqueued(
        worker: QPBX.Fax.ReceiveJob,
        args: %{
          box_id: box.id,
          caller: "+97221234567",
          number: "+97239990002",
          vars: %{"fax_document_transferred_pages" => "2", "fax_remote_station_id" => "ACME"}
        }
      )
    end

    test "call types: a fax extension takes the call as a fax; a mixed one listens first (tone: fax, none: rings)",
         %{fs: fs, tenant: t} do
      {:ok, _} =
        Core.update_plan(Core.get_plan!(t.plan_id), %{features: %{"fax" => true}}, @actor)

      scope = Core.scope_for(user_fixture(t, "tenant_admin"))
      {:ok, box} = Core.create_fax_box(scope, %{name: "Desk fax"}, @actor)
      e102 = Enum.find(Core.list_extensions(scope), &(&1.number == "102"))

      call = fn uuid ->
        park(fs, uuid, %{
          "variable_sip_h_X-QPBX-Source" => "device",
          "variable_sip_h_X-QPBX-Tenant" => t.id,
          "variable_sip_h_X-QPBX-Auth-User" => "101-desk",
          "Caller-Destination-Number" => "102",
          "Caller-Caller-ID-Number" => "101-desk"
        })
      end

      # Fax only: no phone rings, received into the box as the extension's number.
      {:ok, _} =
        Core.update_extension(scope, e102, %{call_type: "fax", fax_box_id: box.id}, @actor)

      Cache.clear()
      call.("ct-1")
      assert %{app: "answer"} = recv_sendmsg(fs, "ct-1")
      for _ <- 1..3, do: assert(%{app: "set"} = recv_sendmsg(fs, "ct-1"))
      assert %{app: "set", arg: "fax_ident=102"} = recv_sendmsg(fs, "ct-1")
      assert %{app: "rxfax"} = recv_sendmsg(fs, "ct-1")

      # Mixed: answered, ringing while listening; then whatever was heard.
      {:ok, _} =
        Core.update_extension(
          scope,
          Core.get_extension!(scope, e102.id),
          %{call_type: "mixed"},
          @actor
        )

      Cache.clear()

      listen = fn uuid, heard ->
        call.(uuid)
        assert %{app: "answer"} = recv_sendmsg(fs, uuid)
        assert %{app: "set", arg: "transfer_ringback=" <> _} = recv_sendmsg(fs, uuid)

        assert %{app: "spandsp_start_fax_detect", arg: "set qpbx_fax_tone=true 10"} =
                 recv_sendmsg(fs, uuid)

        assert %{app: "playback", arg: "tone_stream://" <> _, event_uuid: id} =
                 recv_sendmsg(fs, uuid)

        event(fs, %{
          "Event-Name" => "CHANNEL_EXECUTE_COMPLETE",
          "Unique-ID" => uuid,
          "Application" => "playback",
          "Application-UUID" => id
        })

        assert %{app: "spandsp_stop_fax_detect"} = recv_sendmsg(fs, uuid)

        assert "api uuid_getvar " <> ^uuid <> " qpbx_fax_tone" =
                 recv_command(fs, Process.delete(:fs_rest) || "")

        body = if heard, do: "true", else: "_undef_"

        send_frame(
          fs,
          "Content-Type: api/response\nContent-Length: #{byte_size(body)}\n\n#{body}"
        )
      end

      listen.("ct-2", true)
      assert %{app: "answer"} = recv_sendmsg(fs, "ct-2")
      for _ <- 1..4, do: assert(%{app: "set"} = recv_sendmsg(fs, "ct-2"))
      assert %{app: "rxfax"} = recv_sendmsg(fs, "ct-2")

      listen.("ct-3", false)
      assert %{app: "set", arg: "call_timeout=20"} = recv_sendmsg(fs, "ct-3")
      assert %{app: "bridge", arg: dial} = recv_sendmsg(fs, "ct-3")
      assert dial =~ "sofia/qpbx/102-desk@#{t.sip_domain}"

      # The box must be the tenant's, and there must be one.
      assert {:error, cs} =
               Core.update_extension(scope, e102, %{call_type: "fax", fax_box_id: nil}, @actor)

      assert cs.errors[:fax_box_id]

      assert {:error, cs} =
               Core.update_extension(scope, e102, %{fax_box_id: Ecto.UUID.generate()}, @actor)

      assert cs.errors[:fax_box_id]
    end

    test "incoming call rules: a blocked caller is refused with the rule noted; a private one sent elsewhere; others ring",
         %{fs: fs, tenant: t} do
      scope = Core.scope_for(user_fixture(t, "tenant_admin"))
      p = %Core.Scope{kind: :platform}

      {:ok, trunk} =
        Core.create_trunk(
          p,
          %{name: "In", auth_mode: "ip", addresses: [%{host: "192.0.2.61"}]},
          @actor
        )

      {:ok, did} =
        Core.create_did(p, %{number: "+97239990004", trunk_id: trunk.id, tenant_id: t.id}, @actor)

      e101 = Enum.find(Core.list_extensions(scope), &(&1.number == "101"))
      e102 = Enum.find(Core.list_extensions(scope), &(&1.number == "102"))

      {:ok, _} =
        Core.set_did_destination(
          scope,
          Core.get_did!(scope, did.id),
          %{destination_type: "extension", destination_id: e101.id},
          @actor
        )

      {:ok, _} =
        Core.create_inbound_rule(
          scope,
          %{match: "number", pattern: "0501234567", action: "block", name: "Spammer"},
          @actor
        )

      {:ok, _} =
        Core.create_inbound_rule(
          scope,
          %{
            did_id: did.id,
            match: "private",
            action: "send",
            destination_type: "extension",
            destination_id: e102.id
          },
          @actor
        )

      Cache.clear()

      carrier = fn uuid, caller, extra ->
        park(
          fs,
          uuid,
          Map.merge(
            %{
              "variable_sip_h_X-QPBX-Source" => "trunk",
              "variable_sip_h_X-QPBX-Trunk" => trunk.id,
              "Caller-Destination-Number" => "+97239990004",
              "Caller-Caller-ID-Number" => caller
            },
            extra
          )
        )
      end

      carrier.("in-1", "+972501234567", %{})
      assert %{command: "hangup", cause: "CALL_REJECTED"} = recv_sendmsg(fs, "in-1")
      assert "set qpbx_note=incoming rule: Spammer" in Process.get(:cdr_tags)

      # Withheld by the carrier (Privacy: id), or no number at all: private.
      for {uuid, caller, extra} <- [
            {"in-2", "+972521112222", %{"Caller-Privacy-Hide-Number" => "true"}},
            {"in-3", "anonymous", %{}}
          ] do
        carrier.(uuid, caller, extra)
        assert %{app: "set", arg: "call_timeout=20"} = recv_sendmsg(fs, uuid)
        assert "set qpbx_note=incoming rule: private" in Process.get(:cdr_tags)
        Process.delete(:cdr_tags)
        assert %{app: "bridge", arg: dial} = recv_sendmsg(fs, uuid)
        assert dial =~ "102-desk@"
      end

      carrier.("in-4", "+972521112222", %{})
      assert %{app: "set", arg: "call_timeout=20"} = recv_sendmsg(fs, "in-4")
      assert %{app: "bridge", arg: dial} = recv_sendmsg(fs, "in-4")
      assert dial =~ "101-desk@"

      assert %{result: :blocked, rule: %{name: "Spammer"}} =
               QPBX.Telephony.explain_inbound(scope, did.id, "050-123-4567")

      assert %{result: :sent, caller: :private} =
               QPBX.Telephony.explain_inbound(scope, did.id, "")

      assert %{result: :allowed, rule: nil} = QPBX.Telephony.explain_inbound(scope, nil, "")
      assert %{result: :invalid} = QPBX.Telephony.explain_inbound(scope, nil, "abc")
    end

    test "a mobile app extension: woken, dialled at once with the token; never reached, it waits for the phone to register and dials again; timeout and hang-up cancel",
         %{fs: fs, tenant: t} do
      Application.put_env(:qpbx, :push_gateway, QPBX.Notify.Push.FakeGateway)
      Application.put_env(:qpbx, :push_test_pid, self())

      on_exit(fn ->
        Application.delete_env(:qpbx, :push_gateway)
        Application.delete_env(:qpbx, :push_test_pid)
      end)

      PushWake.reset_rate()

      {:ok, _} =
        Core.update_platform_settings(
          %{push_provider: "gateway", push_url: "https://gw.test/notify"},
          @actor
        )

      scope = Core.scope_for(user_fixture(t, "tenant_admin"))

      {:ok, _} =
        Core.put_push_settings(scope, %{push_token: "meow_pbx_t", wait_seconds: 3}, @actor)

      e102 = Enum.find(Core.list_extensions(scope), &(&1.number == "102"))
      {:ok, _} = Core.update_extension(scope, e102, %{push_wake: true}, @actor)
      Cache.clear()

      call = fn uuid ->
        park(fs, uuid, %{
          "variable_sip_h_X-QPBX-Source" => "device",
          "variable_sip_h_X-QPBX-Tenant" => t.id,
          "variable_sip_h_X-QPBX-Auth-User" => "101-desk",
          "Caller-Destination-Number" => "102",
          "Caller-Caller-ID-Number" => "101-desk"
        })

        assert %{app: "ring_ready"} = recv_sendmsg(fs, uuid)
        assert %{app: "set", arg: "call_timeout=20"} = recv_sendmsg(fs, uuid)
        assert %{app: "bridge", arg: dial, event_uuid: id} = recv_sendmsg(fs, uuid)
        assert dial =~ "sip_h_X-Meow-Push=qpbx-#{uuid}" and dial =~ "102-desk@"
        # ring_ready rings the caller's own channel, as FreeSWITCH reports it: not the phone.
        event(fs, %{"Event-Name" => "CHANNEL_PROGRESS", "Unique-ID" => uuid})
        assert_receive {:push, :wake, %{tenant_id: tid, extension: "102", call_token: token}}
        assert tid == t.id and token == "qpbx-" <> uuid
        id
      end

      # Never reached (a sleeping app's old connection is gone: Kamailio's 477, which FreeSWITCH
      # reports as NORMAL_UNSPECIFIED), then the woken phone registers: dialled again, answered.
      id = call.("pw-1")
      complete(fs, "pw-1", id, "NORMAL_UNSPECIFIED")
      Process.sleep(100)
      QPBX.Telephony.registration_seen(t.id, e102.id, "102-desk")
      assert %{app: "set", arg: "call_timeout=20"} = recv_sendmsg(fs, "pw-1")
      assert %{app: "bridge", arg: dial, event_uuid: id2} = recv_sendmsg(fs, "pw-1")
      assert dial =~ "sip_h_X-Meow-Push=qpbx-pw-1"
      complete(fs, "pw-1", id2, "SUCCESS")
      assert %{command: "hangup"} = recv_sendmsg(fs, "pw-1")
      refute_received {:push, :cancel, _}

      # Nothing registers within the wait: cancelled (timeout), then the no-answer steps.
      id = call.("pw-2")
      complete(fs, "pw-2", id, "USER_NOT_REGISTERED")
      assert_receive {:push, :cancel, %{reason: "timeout", call_token: "qpbx-pw-2"}}, 4_000
      # 102's no-answer step (no mailbox: "not available", then the call ends).
      assert %{app: "set", arg: "sip_ignore_remote_cause=true"} = recv_sendmsg(fs, "pw-2")
      assert %{app: "sched_hangup", arg: "+20 NO_ANSWER"} = recv_sendmsg(fs, "pw-2")

      for app <- ~w(pre_answer sleep playback),
          do: assert(%{app: ^app} = recv_sendmsg(fs, "pw-2"))

      assert %{command: "execute", app: "hangup"} = recv_sendmsg(fs, "pw-2")

      # The caller hangs up while it waits: cancelled (caller_gone).
      id = call.("pw-3")
      complete(fs, "pw-3", id, "USER_NOT_REGISTERED")
      Process.sleep(100)

      event(fs, %{
        "Event-Name" => "CHANNEL_HANGUP_COMPLETE",
        "Unique-ID" => "pw-3",
        "Hangup-Cause" => "NORMAL_CLEARING"
      })

      assert_receive {:push, :cancel, %{reason: "caller_gone", call_token: "qpbx-pw-3"}}
    end

    test "a desk phone and a mobile app: the app registers while the desk phone rings, rings too and takes the call; the desk phone answering, or nobody, ends its ringing",
         %{fs: fs, tenant: t} do
      Application.put_env(:qpbx, :push_gateway, QPBX.Notify.Push.FakeGateway)
      Application.put_env(:qpbx, :push_test_pid, self())

      on_exit(fn ->
        Application.delete_env(:qpbx, :push_gateway)
        Application.delete_env(:qpbx, :push_test_pid)
      end)

      PushWake.reset_rate()

      {:ok, _} =
        Core.update_platform_settings(
          %{push_provider: "gateway", push_url: "https://gw.test/notify"},
          @actor
        )

      scope = Core.scope_for(user_fixture(t, "tenant_admin"))
      {:ok, _} = Core.put_push_settings(scope, %{push_token: "meow_pbx_t"}, @actor)
      e102 = Enum.find(Core.list_extensions(scope), &(&1.number == "102"))
      {:ok, _, _} = Core.add_device(scope, e102, %{label: "app", kind: "mobile"}, @actor)
      # A MAC: surely a desk phone.
      mac = "001565#{:rand.uniform(899_999) + 100_000}"

      QPBX.Repo.update_all(Ecto.Query.where(Core.Device, label: "desk", extension_id: ^e102.id),
        set: [mac: mac]
      )

      {:ok, _} = Core.update_extension(scope, e102, %{push_wake: true}, @actor)
      e101 = Enum.find(Core.list_extensions(scope), &(&1.number == "101"))

      {:ok, _} =
        Core.update_extension(
          scope,
          e101,
          %{name: "Front qpbx_push_leg=#{Ecto.UUID.generate()}"},
          @actor
        )

      Cache.clear()
      app = "102-app@#{t.sip_domain}"
      seen = &QPBX.Telephony.registration_seen(t.id, e102.id, &1)

      call = fn uuid ->
        park(fs, uuid, %{
          "variable_sip_h_X-QPBX-Source" => "device",
          "variable_sip_h_X-QPBX-Tenant" => t.id,
          "variable_sip_h_X-QPBX-Auth-User" => "101-desk",
          "Caller-Destination-Number" => "102",
          "Caller-Caller-ID-Number" => "101-desk",
          "Caller-Caller-ID-Name" => "Front Desk"
        })

        assert %{app: "set_profile_var"} = recv_sendmsg(fs, uuid)
        assert %{app: "ring_ready"} = recv_sendmsg(fs, uuid)
        assert %{app: "set", arg: "call_timeout=20"} = recv_sendmsg(fs, uuid)
        assert %{app: "bridge", event_uuid: id} = recv_sendmsg(fs, uuid)
        assert_receive {:push, :wake, _}
        id
      end

      # The app registers: no leg of this call has it, so it is rung. Returns the leg's UUID.
      joins = fn uuid ->
        seen.("102-app")
        assert recv_api(fs, ~s({"row_count":0})) == "api show channels like #{app} as json"
        assert "bgapi originate {" <> rest = recv_bgapi(fs)
        assert rest =~ "sip_h_X-Meow-Push=qpbx-#{uuid}" and rest =~ "originating_leg_uuid=#{uuid}"

        # Quoted for the API; the marker in the name is not taken for the leg's own (the job below).
        assert rest =~ "origination_caller_id_name='Front qpbx_push_leg="
        assert rest =~ "/#{app} &park()" and not (rest =~ "102-desk")
        [_, leg] = Regex.run(~r/origination_uuid=([0-9a-f-]{36})/, rest)
        {leg, "{" <> rest}
      end

      job = fn arg, body ->
        event(fs, %{
          "Event-Name" => "BACKGROUND_JOB",
          "Job-Command" => "originate",
          "Job-Command-Arg" => arg,
          "_body" => body
        })
      end

      bridge = fn uuid, leg, login, history ->
        event(fs, %{
          "Event-Name" => "CHANNEL_BRIDGE",
          "Unique-ID" => uuid,
          "Other-Leg-Unique-ID" => leg,
          "Other-Leg-Channel-Name" => "sofia/qpbx/#{login}@#{t.sip_domain}",
          "variable_transfer_history" => history
        })
      end

      # A desk phone's renewal is not the app. The app answers: the caller is answered and moved to
      # it, the dial's end is not a no-answer, and the call ends with that conversation.
      id = call.("pj-1")
      seen.("102-desk")
      {leg, arg} = joins.("pj-1")
      job.(arg, "+OK #{leg}\n")
      assert recv_api(fs, "+OK") == "api uuid_answer pj-1"
      assert recv_api(fs, "+OK") == "api uuid_bridge pj-1 #{leg}"
      bridge.("pj-1", leg, "102-app", "1:x:uuid_br:#{leg}")
      complete(fs, "pj-1", id, "ORIGINATOR_CANCEL")

      event(fs, %{
        "Event-Name" => "CHANNEL_UNBRIDGE",
        "Unique-ID" => "pj-1",
        "variable_transfer_history" => "1:x:uuid_br:#{leg}"
      })

      assert %{command: "hangup"} = recv_sendmsg(fs, "pj-1")
      refute_received {:push, :cancel, _}

      # The app has the call already (it was open) and renews: not rung twice. Then the desk phone
      # answers a call whose app never came: told so.
      _ = call.("pj-2")
      seen.("102-app")

      row =
        &~s({"row_count":1,"rows":[{"uuid":"b","name":"sofia/qpbx/#{app}","callstate":"#{&1}"}]})

      assert recv_api(fs, row.("RINGING")) == "api show channels like #{app} as json"
      assert recv_api(fs, "pj-2") == "api uuid_getvar b originating_leg_uuid"
      event(fs, %{"Event-Name" => "CHANNEL_HANGUP_COMPLETE", "Unique-ID" => "pj-2"})

      _ = call.("pj-3")
      bridge.("pj-3", "b-3", "102-desk", nil)
      assert_receive {:push, :cancel, %{reason: "answered_elsewhere", call_token: "qpbx-pj-3"}}

      # The desk phone answers while the app rings; an answer of the app right then is hung up.
      _ = call.("pj-4")
      {leg, arg} = joins.("pj-4")
      bridge.("pj-4", "b-4", "102-desk", nil)
      assert recv_api(fs, "+OK") == "api uuid_kill #{leg} LOSE_RACE"
      job.(arg, "+OK #{leg}\n")
      assert recv_api(fs, "+OK") == "api uuid_kill #{leg} ORIGINATOR_CANCEL"

      # Nobody answers: the app's ringing ends with the dial.
      id = call.("pj-5")
      {leg, _arg} = joins.("pj-5")
      complete(fs, "pj-5", id, "NO_ANSWER")
      assert recv_api(fs, "+OK") == "api uuid_kill #{leg} ORIGINATOR_CANCEL"

      for _ <- 1..6, do: recv_sendmsg(fs, "pj-5")

      # Its first INVITE went to the connection it had before it slept: that leg ends, rung anew.
      # The desk phone declines: the app rings on. It registers again: not rung twice. It answers.
      id = call.("pj-6")
      seen.("102-app")
      assert recv_api(fs, row.("DOWN")) =~ "api show channels like"
      assert recv_api(fs, "pj-6") == "api uuid_getvar b originating_leg_uuid"
      assert recv_api(fs, "+OK") == "api uuid_kill b NO_USER_RESPONSE"
      "bgapi " <> _ = cmd = recv_bgapi(fs)
      [_, leg] = Regex.run(~r/origination_uuid=([0-9a-f-]{36})/, cmd)
      complete(fs, "pj-6", id, "USER_BUSY")
      seen.("102-app")
      job.(cmd, "+OK #{leg}\n")
      assert recv_api(fs, "+OK") == "api uuid_answer pj-6"
      assert recv_api(fs, "+OK") == "api uuid_bridge pj-6 #{leg}"
      bridge.("pj-6", leg, "102-app", nil)

      # Both decline: the next step (102 forwards to 101 when busy). Transferred while ringing: the app stops.
      # At most 6 wake-ups a minute.
      PushWake.reset_rate()
      id = call.("pj-7")
      {_leg, arg} = joins.("pj-7")
      complete(fs, "pj-7", id, "USER_BUSY")
      job.(arg, "-ERR USER_BUSY\n")
      assert %{app: "set", arg: "call_timeout=20"} = recv_sendmsg(fs, "pj-7")
      assert %{app: "bridge", arg: dial} = recv_sendmsg(fs, "pj-7")
      assert dial =~ "101-desk@"

      id = call.("pj-8")
      {leg, _arg} = joins.("pj-8")

      event(fs, %{
        "Event-Name" => "CHANNEL_EXECUTE_COMPLETE",
        "Unique-ID" => "pj-8",
        "Application-UUID" => id,
        "variable_transfer_history" => "1:x:bl_xfer:103"
      })

      assert recv_api(fs, "+OK") == "api uuid_kill #{leg} LOSE_RACE"
    end

    test "a wake-up call to a mobile app: woken, dialled with the token; never reached, dialled again once it registers; a failed dial is a missed try at once",
         %{fs: fs, tenant: t} do
      Application.put_env(:qpbx, :push_gateway, QPBX.Notify.Push.FakeGateway)
      Application.put_env(:qpbx, :push_test_pid, self())

      on_exit(fn ->
        Application.delete_env(:qpbx, :push_gateway)
        Application.delete_env(:qpbx, :push_test_pid)
      end)

      PushWake.reset_rate()

      {:ok, _} =
        Core.update_platform_settings(
          %{push_provider: "gateway", push_url: "https://gw.test/notify"},
          @actor
        )

      scope = Core.scope_for(user_fixture(t, "tenant_admin"))

      {:ok, _} =
        Core.put_push_settings(scope, %{push_token: "meow_pbx_t", wait_seconds: 3}, @actor)

      e102 = Enum.find(Core.list_extensions(scope), &(&1.number == "102"))
      {:ok, _} = Core.update_extension(scope, e102, %{push_wake: true}, @actor)
      Cache.clear()

      due = fn ->
        {:ok, w} = QPBX.Telephony.set_wakeup(scope, e102.id, %{"at" => "07:30"}, @actor)
        now = DateTime.utc_now() |> DateTime.truncate(:second)

        QPBX.Repo.update_all(Ecto.Query.where(QPBX.Telephony.Wakeup, id: ^w.id),
          set: [next_at: now]
        )

        QPBX.Telephony.Wakeups.Scheduler.tick(now)
        assert_receive {:push, :wake, %{extension: "102", call_token: token}}
        {w, token}
      end

      originate = fn w, token ->
        cmd = recv_command(fs, Process.delete(:fs_rest) || "")
        send_frame(fs, "Content-Type: command/reply\nReply-Text: +OK Job-UUID: j1\n\n")
        assert "bgapi originate {sip_h_X-Meow-Push=" <> _ = cmd
        assert cmd =~ "sip_h_X-Meow-Push=#{token}" and cmd =~ "qpbx_wakeup=#{w.id}"
        String.replace_prefix(cmd, "bgapi originate ", "")
      end

      job = fn arg, body ->
        event(fs, %{
          "Event-Name" => "BACKGROUND_JOB",
          "Job-Command" => "originate",
          "Job-Command-Arg" => arg,
          "_body" => body
        })
      end

      # Never reached (the sleeping app), then it registers: dialled again with the same token;
      # not answered there: a missed try at once, the next in 5 minutes, no cancel.
      {w, token} = due.()
      job.(originate.(w, token), "-ERR NO_USER_RESPONSE\n")
      Process.sleep(100)
      QPBX.Telephony.registration_seen(t.id, e102.id, "102-desk")
      job.(originate.(w, token), "-ERR NO_ANSWER\n")
      Process.sleep(200)
      w1 = QPBX.Repo.get!(QPBX.Telephony.Wakeup, w.id)
      assert w1.calling_at == nil and w1.tries == 1
      assert DateTime.diff(w1.next_at, DateTime.utc_now()) in 290..300
      refute_received {:push, :cancel, _}

      # Never reached and never registers within the wait: cancelled, a missed try.
      {w, token} = due.()
      job.(originate.(w, token), "-ERR USER_NOT_REGISTERED\n")
      assert_receive {:push, :cancel, %{reason: "timeout", call_token: ^token}}, 5_000
      Process.sleep(100)
      assert %{calling_at: nil} = QPBX.Repo.get!(QPBX.Telephony.Wakeup, w.id)
    end

    test "a ring group with a mobile app member: woken, the step waits for it, then dials once (also when it never registers)",
         %{fs: fs, tenant: t} do
      Application.put_env(:qpbx, :push_gateway, QPBX.Notify.Push.FakeGateway)
      Application.put_env(:qpbx, :push_test_pid, self())

      on_exit(fn ->
        Application.delete_env(:qpbx, :push_gateway)
        Application.delete_env(:qpbx, :push_test_pid)
      end)

      PushWake.reset_rate()

      {:ok, _} =
        Core.update_platform_settings(
          %{push_provider: "gateway", push_url: "https://gw.test/notify"},
          @actor
        )

      scope = Core.scope_for(user_fixture(t, "tenant_admin"))

      {:ok, _} =
        Core.put_push_settings(scope, %{push_token: "meow_pbx_t", wait_seconds: 3}, @actor)

      e102 = Enum.find(Core.list_extensions(scope), &(&1.number == "102"))
      {:ok, _} = Core.update_extension(scope, e102, %{push_wake: true}, @actor)

      {:ok, _} =
        Core.create_ring_group(
          scope,
          %{name: "G", number: "600", members: [%{type: "extension", extension_id: e102.id}]},
          @actor
        )

      Cache.clear()

      call = fn uuid ->
        park(fs, uuid, %{
          "variable_sip_h_X-QPBX-Source" => "device",
          "variable_sip_h_X-QPBX-Tenant" => t.id,
          "variable_sip_h_X-QPBX-Auth-User" => "101-desk",
          "Caller-Destination-Number" => "600",
          "Caller-Caller-ID-Number" => "101-desk"
        })

        assert %{app: "ring_ready"} = recv_sendmsg(fs, uuid)
        assert_receive {:push, :wake, %{extension: "102", call_token: token}}
        assert token == "qpbx-" <> uuid
      end

      # The woken phone registers: the step dials, with the token.
      call.("pg-1")
      Process.sleep(100)
      QPBX.Telephony.registration_seen(t.id, e102.id, "102-desk")
      assert %{app: "set", arg: "call_timeout=" <> _} = recv_sendmsg(fs, "pg-1")
      assert %{app: "bridge", arg: dial} = recv_sendmsg(fs, "pg-1")
      assert dial =~ "sip_h_X-Meow-Push=qpbx-pg-1" and dial =~ "102-desk@"

      # Nothing registers within the wait: cancelled, then dialled once, not woken again.
      call.("pg-2")
      assert_receive {:push, :cancel, %{reason: "timeout", call_token: "qpbx-pg-2"}}, 4_000
      assert %{app: "set", arg: "call_timeout=" <> _} = recv_sendmsg(fs, "pg-2")
      assert %{app: "bridge", arg: dial} = recv_sendmsg(fs, "pg-2")
      assert dial =~ "102-desk@"
      refute_receive {:push, :wake, _}, 500
    end

    test "sending a fax: the route's first carrier fails, the next one takes it; txfax's result is the fax's",
         %{fs: fs, tenant: tenant} do
      {:ok, _} =
        Core.update_plan(Core.get_plan!(tenant.plan_id), %{features: %{"fax" => true}}, @actor)

      scope = Core.scope_for(user_fixture(tenant, "tenant_admin"))
      p = %Core.Scope{kind: :platform}

      {:ok, t1} =
        Core.create_trunk(
          p,
          %{name: "A", auth_mode: "ip", addresses: [%{host: "192.0.2.91"}]},
          @actor
        )

      {:ok, t2} =
        Core.create_trunk(
          p,
          %{
            name: "B",
            auth_mode: "ip",
            fax_mode: "g711",
            ecm: false,
            addresses: [%{host: "192.0.2.92"}]
          },
          @actor
        )

      {:ok, _} =
        Core.create_route(
          scope,
          %{
            name: "IL",
            prefixes: ["+972"],
            destination_class: "local",
            trunk_ids: [t1.id, t2.id]
          },
          @actor
        )

      {:ok, box} = Core.create_fax_box(scope, %{name: "Out"}, @actor)

      {:ok, did} =
        Core.create_did(
          p,
          %{number: "+97239990003", trunk_id: t1.id, tenant_id: tenant.id},
          @actor
        )

      {:ok, _} =
        Core.set_did_destination(
          scope,
          Core.get_did!(scope, did.id),
          %{destination_type: "fax_box", destination_id: box.id},
          @actor
        )

      Cache.clear()

      {:ok, f} =
        QPBX.Fax.submit(
          scope,
          %{"to" => "0521234567", "fax_box_id" => box.id, "document" => "%PDF page"},
          @actor
        )

      task = Task.async(fn -> perform_job(QPBX.Telephony.FaxSend, %{"fax_id" => f.id}) end)

      place = fn ->
        cmd = recv_command(fs, Process.delete(:fs_rest) || "")
        send_frame(fs, "Content-Type: command/reply\nReply-Text: +OK Job-UUID: j\n\n")
        [_, uuid] = Regex.run(~r/origination_uuid=([0-9a-f-]+)/, cmd)
        {cmd, uuid}
      end

      # Trunk A (mode t38, ECM): its carrier fails.
      {cmd, u1} = place.()
      assert cmd =~ "fax_enable_t38_request=true" and cmd =~ "fax_use_ecm=true"
      assert cmd =~ "fax_ident=+97239990003" and cmd =~ "sofia/qpbx/+972521234567@192.0.2.91"
      assert cmd =~ ~r/&txfax\(.*\.tif\)$/

      event(fs, %{
        "Event-Name" => "CHANNEL_HANGUP_COMPLETE",
        "Unique-ID" => u1,
        "Hangup-Cause" => "NORMAL_TEMPORARY_FAILURE"
      })

      # Trunk B (mode g711, no ECM): answered, the fax goes.
      {cmd, u2} = place.()
      assert cmd =~ "fax_enable_t38=false" and cmd =~ "fax_use_ecm=false"
      event(fs, %{"Event-Name" => "CHANNEL_ANSWER", "Unique-ID" => u2})

      event(fs, %{
        "Event-Name" => "CHANNEL_EXECUTE_COMPLETE",
        "Unique-ID" => u2,
        "Application" => "txfax",
        "variable_fax_success" => "1",
        "variable_fax_result_text" => "OK",
        "variable_fax_document_transferred_pages" => "1",
        "variable_fax_remote_station_id" => "FAR"
      })

      event(fs, %{
        "Event-Name" => "CHANNEL_HANGUP_COMPLETE",
        "Unique-ID" => u2,
        "Hangup-Cause" => "NORMAL_CLEARING",
        "variable_billsec" => "35"
      })

      assert :ok = Task.await(task, 10_000)

      assert %{status: "sent", pages: 1, remote_station: "FAR", attempts: 1, duration: 35} =
               QPBX.Repo.get!(QPBX.Fax.Record, f.id)
    end

    test "Reach: the first carrier fails, the next one's answer gets the menu; keys, connected and the result are told",
         %{fs: fs, tenant: tenant} do
      %{scope: scope, ivr: ivr} = reach_fixture(tenant)
      reseller = reseller_of(tenant)
      QPBX.Events.subscribe(QPBX.Events.ReachEvent)

      {:ok, c} =
        QPBX.Telephony.reach_call(
          scope,
          %{"number" => "0521234567", "ivr_id" => ivr.id, "external_id" => "order 7"},
          @actor
        )

      id = c.id
      task = Task.async(fn -> perform_job(QPBX.Telephony.ReachDial, %{"reach_id" => id}) end)

      {cmd, _} = reach_try(fs)
      assert cmd =~ "sofia/qpbx/+972521234567@192.0.2.91" and cmd =~ "qpbx_reach=#{id}"
      assert cmd =~ "+97239990003" and cmd =~ "originate_timeout=45"
      assert_receive {:event, %{type: "placed", reach_call_id: ^id, external_id: "order 7"}}
      reach_result(fs, cmd, "-ERR NORMAL_TEMPORARY_FAILURE")

      {cmd, uuid} = reach_try(fs)
      assert cmd =~ "@192.0.2.92"

      park(fs, uuid, reach_vars(cmd))
      reach_result(fs, cmd, "+OK #{uuid}")
      assert :ok = Task.await(task, 5_000)
      # A key with no option, then 1: the extension rings, showing the person called.
      key = fn value, attempt, app_uuid ->
        event(fs, %{
          "Event-Name" => "CHANNEL_EXECUTE_COMPLETE",
          "Unique-ID" => uuid,
          "Application" => "play_and_get_digits",
          "Application-UUID" => app_uuid,
          "variable_qpbx_ivr#{attempt}" => value
        })
      end

      # The carrier leg's headers never reach the phones rung next.
      assert %{arg: "sip_h_X-QPBX-Trunk-Edge"} = until_app(fs, uuid, "unset")
      assert %{arg: "sip_h_P-Asserted-Identity"} = until_app(fs, uuid, "unset")
      %{event_uuid: menu} = until_app(fs, uuid, "play_and_get_digits")
      assert_receive {:event, %{type: "answered", call_id: ^uuid, number: "+972521234567"}}
      assert lines(tenant, reseller) == {1, 1, 1}
      key.("9", 1, menu)
      assert_receive {:event, %{type: "key", key: %{key: "9", valid: false, menu: "Reach menu"}}}
      %{event_uuid: menu} = until_app(fs, uuid, "play_and_get_digits")
      key.("1", 2, menu)
      assert_receive {:event, %{type: "key", key: %{key: "1", valid: true}}}
      assert %{arg: dial} = until_app(fs, uuid, "bridge")
      assert dial =~ "sofia/qpbx/101-desk@" and dial =~ "0521234567"
      # That key also means "do not call again".
      assert [%{number: "+972521234567", source: "menu"}] = QPBX.Reach.list_opt_outs(scope)

      assert [%{from: "+97239990003", to: "+972521234567", direction: "outbound"}] =
               QPBX.Telephony.list_live_calls(scope)

      event(fs, %{"Event-Name" => "CHANNEL_BRIDGE", "Unique-ID" => uuid})
      assert_receive {:event, %{type: "connected", target: %{type: "extension", number: "101"}}}

      event(fs, %{
        "Event-Name" => "CHANNEL_HANGUP_COMPLETE",
        "Unique-ID" => uuid,
        "Hangup-Cause" => "NORMAL_CLEARING"
      })

      assert_receive {:event, %{type: "ended", outcome: "answered", keys: [_, _]}}

      assert %{status: "done", outcome: "answered", keys: [%{"key" => "9"}, %{"key" => "1"}]} =
               QPBX.Repo.get!(QPBX.Reach.Call, id)
    end

    test "Reach: busy is the end; a dial rule refuses; an emergency number is never taken", %{
      fs: fs,
      tenant: tenant
    } do
      %{scope: scope, ivr: ivr, platform: p, trunk: trunk} = reach_fixture(tenant)
      attrs = %{"number" => "0521234567", "ivr_id" => ivr.id}
      {:ok, c} = QPBX.Telephony.reach_call(scope, attrs, @actor)
      task = Task.async(fn -> perform_job(QPBX.Telephony.ReachDial, %{"reach_id" => c.id}) end)
      {cmd, _} = reach_try(fs)
      reach_result(fs, cmd, "-ERR USER_BUSY")
      assert :ok = Task.await(task, 5_000)

      assert %{outcome: "busy", reason: "USER_BUSY", answered_at: nil} =
               QPBX.Repo.get!(QPBX.Reach.Call, c.id)

      {:ok, c} = QPBX.Telephony.reach_call(scope, %{attrs | "number" => "+15551234567"}, @actor)
      assert :ok = perform_job(QPBX.Telephony.ReachDial, %{"reach_id" => c.id})
      assert %{outcome: "refused"} = QPBX.Repo.get!(QPBX.Reach.Call, c.id)

      {:ok, _} =
        Core.create_emergency_route(
          p,
          %{number: "100", country_code: "972", trunk_id: trunk.id},
          @actor
        )

      Cache.clear()

      for number <- ["100", "+972100"] do
        assert {:error, %Ecto.Changeset{errors: [number: {"is an emergency number", _}]}} =
                 QPBX.Telephony.reach_call(scope, %{attrs | "number" => number}, @actor)
      end
    end

    test "Reach: a test call to an extension rings its phones, is internal and costs nothing outside",
         %{fs: fs, tenant: tenant} do
      %{scope: scope, ivr: ivr} = reach_fixture(tenant)
      QPBX.Events.subscribe(QPBX.Events.ReachEvent)
      attrs = %{"number" => "101", "ivr_id" => ivr.id, "test" => true}
      {:ok, %{id: id}} = QPBX.Telephony.reach_call(scope, attrs, @actor)
      task = Task.async(fn -> perform_job(QPBX.Telephony.ReachDial, %{"reach_id" => id}) end)

      {cmd, uuid} = reach_try(fs)
      assert cmd =~ "sofia/qpbx/101-desk@" and cmd =~ "origination_caller_id_number=+97239990003"
      refute cmd =~ "qpbx_reach_class"
      park(fs, uuid, reach_vars(cmd))
      reach_result(fs, cmd, "+OK #{uuid}")
      assert :ok = Task.await(task, 5_000)
      until_app(fs, uuid, "play_and_get_digits")

      assert [%{from: "+97239990003", to: "101", direction: "internal"}] =
               QPBX.Telephony.list_live_calls(scope)

      assert Admission.count({:out, tenant.id}) == 0

      event(fs, %{
        "Event-Name" => "CHANNEL_HANGUP_COMPLETE",
        "Unique-ID" => uuid,
        "Hangup-Cause" => "NORMAL_CLEARING"
      })

      assert_receive {:event, %{type: "ended", test: true, outcome: "answered"}}
      assert Usage.used(tenant.id, "Etc/UTC", DateTime.utc_now()) == %{}
    end

    test "Reach: a call cut off with its server is ended, so its reference is free again", %{
      tenant: tenant
    } do
      %{scope: scope, ivr: ivr} = reach_fixture(tenant)
      attrs = %{"number" => "0521234567", "ivr_id" => ivr.id, "external_id" => "a"}
      {:ok, queued} = QPBX.Telephony.reach_call(scope, attrs, @actor)
      {:ok, lost} = QPBX.Telephony.reach_call(scope, %{attrs | "external_id" => "b"}, @actor)
      QPBX.Telephony.ReachPlacer.tick(DateTime.utc_now())
      QPBX.Reach.step(lost.id, :answered, %{call_id: Ecto.UUID.generate()})
      QPBX.Repo.update_all(QPBX.Reach.Call, set: [updated_at: ~U[2026-01-01 00:00:00.000000Z]])

      assert :ok = perform_job(QPBX.Telephony.ReachSweep, %{})
      assert %{status: "waiting"} = QPBX.Repo.get!(QPBX.Reach.Call, queued.id)
      assert %{status: "done"} = QPBX.Repo.get!(QPBX.Reach.Call, lost.id)

      QPBX.Repo.delete_all(Oban.Job)
      assert :ok = perform_job(QPBX.Telephony.ReachSweep, %{})
      assert %{outcome: "failed"} = QPBX.Repo.get!(QPBX.Reach.Call, queued.id)
      assert {:ok, _} = QPBX.Telephony.reach_call(scope, attrs, @actor)
    end

    test "a carrier call to an unknown number is refused", %{fs: fs} do
      park(fs, "call-3", %{
        "variable_sip_h_X-QPBX-Source" => "trunk",
        "variable_sip_h_X-QPBX-Trunk" => Ecto.UUID.generate(),
        "Caller-Destination-Number" => "+97299999999"
      })

      assert %{command: "hangup", cause: "UNALLOCATED_NUMBER"} = recv_sendmsg(fs, "call-3")
    end
  end

  defp reseller_of(tenant) do
    attrs = %{name: "R", slug: "reseller-r", plan_ids: [tenant.plan_id]}
    {:ok, reseller} = Core.create_reseller(attrs, @actor)
    {:ok, _} = Core.update_tenant(tenant, %{reseller_id: reseller.id}, @actor)
    Cache.clear()
    reseller
  end

  # Calls counted: of the company, its outside ones, its reseller's.
  defp lines(tenant, reseller) do
    [total: tenant.id, out: tenant.id, reseller: reseller.id]
    |> Enum.map(&Admission.count/1)
    |> List.to_tuple()
  end

  # A company with Reach: two carriers, a number and a menu whose key 1 rings 101.
  defp reach_fixture(tenant) do
    {:ok, _} =
      Core.update_plan(Core.get_plan!(tenant.plan_id), %{features: %{"reach" => true}}, @actor)

    scope = Core.scope_for(user_fixture(tenant, "tenant_admin"))
    p = %Core.Scope{kind: :platform}

    [t1, t2] =
      for {name, host} <- [{"A", "192.0.2.91"}, {"B", "192.0.2.92"}] do
        attrs = %{name: name, auth_mode: "ip", addresses: [%{host: host}]}
        {:ok, trunk} = Core.create_trunk(p, attrs, @actor)
        trunk
      end

    route = %{name: "IL", prefixes: ["+972"], destination_class: "local"}
    {:ok, _} = Core.create_route(scope, Map.put(route, :trunk_ids, [t1.id, t2.id]), @actor)

    {:ok, _} =
      Core.create_did(p, %{number: "+97239990003", trunk_id: t1.id, tenant_id: tenant.id}, @actor)

    e101 = Enum.find(Core.list_extensions(scope), &(&1.number == "101"))
    option = %{key: "1", type: "extension", id: e101.id, opt_out: true}
    {:ok, ivr} = Core.create_ivr(scope, %{name: "Reach menu", options: [option]}, @actor)
    {:ok, _} = QPBX.Reach.put_settings(scope, %{rules: []}, @actor)
    Cache.clear()
    %{scope: scope, ivr: ivr, platform: p, trunk: t1}
  end

  defp reach_try(fs) do
    cmd = recv_command(fs, Process.delete(:fs_rest) || "")
    send_frame(fs, "Content-Type: command/reply\nReply-Text: +OK Job-UUID: j\n\n")
    [_, uuid] = Regex.run(~r/origination_uuid=([0-9a-f-]+)/, cmd)
    {cmd, uuid}
  end

  defp reach_result(fs, "bgapi " <> cmd, body) do
    ["originate", arg] = String.split(cmd, " ", parts: 2)

    event(fs, %{
      "Event-Name" => "BACKGROUND_JOB",
      "Job-Command" => "originate",
      "Job-Command-Arg" => arg,
      "_body" => body
    })
  end

  # The variables an originate sets, as its channel's events carry them.
  defp reach_vars(cmd) do
    for [_, k, v] <- Regex.scan(~r/(qpbx_\w+)=([^,}]*)/, cmd),
        into: %{"Caller-Caller-ID-Number" => "+97239990003"},
        do: {"variable_" <> k, v}
  end

  defp until_app(fs, uuid, app) do
    case recv_sendmsg(fs, uuid) do
      %{app: ^app} = msg -> msg
      _ -> until_app(fs, uuid, app)
    end
  end

  defp collect_states(acc \\ []) do
    receive do
      {:event, %QPBX.Events.CallState{extension: e, direction: d, state: st, peer: peer}} ->
        if e == "102", do: Process.put(:peers_of_102, [peer | Process.get(:peers_of_102, [])])
        collect_states([{e, d, st} | acc])
    after
      100 -> Enum.reverse(acc)
    end
  end

  defp collect_calls(acc \\ []) do
    receive do
      {:event, %QPBX.Events.CallEvent{} = e} -> collect_calls([e | acc])
    after
      200 -> Enum.reverse(acc)
    end
  end

  ## Fake FreeSWITCH helpers

  defp send_frame(fs, data), do: :ok = :gen_tcp.send(fs, data)

  # The connection logs in and subscribes.
  defp accept(listen) do
    {:ok, fs} = :gen_tcp.accept(listen, 5_000)
    send_frame(fs, "Content-Type: auth/request\n\n")
    assert recv_command(fs) == "auth secret-pass"
    send_frame(fs, "Content-Type: command/reply\nReply-Text: +OK accepted\n\n")
    assert "event json CHANNEL_PARK" <> _ = recv_command(fs)
    send_frame(fs, "Content-Type: command/reply\nReply-Text: +OK event listener enabled json\n\n")
    wait_until(fn -> Connection.connected?("127.0.0.1") end)
    fs
  end

  defp park_to_102(fs, uuid, t) do
    park(fs, uuid, %{
      "variable_sip_h_X-QPBX-Source" => "device",
      "variable_sip_h_X-QPBX-Tenant" => t.id,
      "variable_sip_h_X-QPBX-Auth-User" => "101-desk",
      "Caller-Destination-Number" => "102",
      "Caller-Caller-ID-Number" => "101-desk"
    })

    assert %{app: "set"} = recv_sendmsg(fs, uuid)
    assert %{app: "bridge"} = recv_sendmsg(fs, uuid)
  end

  defp event(fs, map) do
    body = Jason.encode!(map)
    send_frame(fs, "Content-Length: #{byte_size(body)}\nContent-Type: text/event-json\n\n#{body}")
  end

  defp park(fs, uuid, vars),
    do:
      event(
        fs,
        Map.merge(
          %{"Event-Name" => "CHANNEL_PARK", "Unique-ID" => uuid, "variable_qpbx_call" => "true"},
          vars
        )
      )

  defp complete(fs, uuid, app_uuid, disposition) do
    event(fs, %{
      "Event-Name" => "CHANNEL_EXECUTE_COMPLETE",
      "Unique-ID" => uuid,
      "Application" => "bridge",
      "Application-UUID" => app_uuid,
      "variable_originate_disposition" => disposition
    })
  end

  # Reads one API command and answers it.
  defp recv_api(fs, body) do
    cmd = recv_command(fs, Process.delete(:fs_rest) || "")
    length = byte_size(body)
    send_frame(fs, "Content-Type: api/response\nContent-Length: #{length}\n\n#{body}")
    cmd
  end

  defp recv_bgapi(fs) do
    cmd = recv_command(fs, Process.delete(:fs_rest) || "")
    send_frame(fs, "Content-Type: command/reply\nReply-Text: +OK Job-UUID: j1\n\n")
    cmd
  end

  # Reads one command (up to the blank line, plus a body if it has a content-length).
  defp recv_command(fs, buffer \\ "") do
    case :binary.split(buffer, "\n\n") do
      [head, rest] ->
        len =
          Regex.run(~r/content-length: (\d+)/i, head)
          |> then(&if(&1, do: String.to_integer(List.last(&1)), else: 0))

        rest = if byte_size(rest) < len, do: rest <> recv!(fs, len - byte_size(rest)), else: rest
        Process.put(:fs_rest, binary_part(rest, len, byte_size(rest) - len))
        if len > 0, do: {head, binary_part(rest, 0, len)}, else: head

      [_] ->
        recv_command(fs, buffer <> recv!(fs, 0))
    end
  end

  defp recv!(fs, n) do
    {:ok, data} = :gen_tcp.recv(fs, n, 5_000)
    data
  end

  defp recv_sendmsg(fs, uuid) do
    {head, body} =
      case recv_command(fs, Process.delete(:fs_rest) || "") do
        {head, body} -> {head, body}
        head -> {head, nil}
      end

    send_frame(fs, "Content-Type: command/reply\nReply-Text: +OK\n\n")
    assert head =~ "sendmsg " <> uuid

    h =
      for l <- String.split(head, "\n"),
          [k, v] <- [String.split(l, ": ", parts: 2)],
          into: %{},
          do: {String.downcase(k), v}

    msg = %{
      command: h["call-command"],
      app: h["execute-app-name"],
      arg: body,
      event_uuid: h["event-uuid"],
      cause: h["hangup-cause"]
    }

    case aside(msg) do
      nil ->
        msg

      {key, item} ->
        Process.put(key, [item | Process.get(key, [])])
        recv_sendmsg(fs, uuid)
    end
  end

  # Kept aside for the tests that check them: CDR tags (qpbx_* variables) and Call.take/1.
  defp aside(%{app: app, arg: "qpbx_" <> _ = arg}) when app in ["set", "export"],
    do: {:cdr_tags, app <> " " <> arg}

  defp aside(%{app: "sched_cancel"}), do: {:taken, "sched_cancel"}
  defp aside(_msg), do: nil

  defp wait_until(fun, tries \\ 250) do
    cond do
      fun.() -> :ok
      tries == 0 -> flunk("condition not met")
      true -> Process.sleep(20) && wait_until(fun, tries - 1)
    end
  end
end
