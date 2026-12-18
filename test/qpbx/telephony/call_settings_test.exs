defmodule QPBX.Telephony.CallSettingsTest do
  @moduledoc """
  A company's call settings (#71): the defaults are what the code had fixed, a saved one reaches
  the next call. Wake-ups, queues and click-to-call: their own tests.
  """
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Core.CallSettings

  alias QPBX.Telephony.{
    Cache,
    ConferenceFlow,
    EmergencyCallbacks,
    Features,
    IvrFlow,
    Paging,
    VoicemailFlow
  }

  @actor {:system, "test"}

  setup do
    t = tenant_fixture()
    %{t: t, scope: %Core.Scope{kind: :tenant, tenant_id: t.id}}
  end

  test "pause reasons: the company's own list, tidied, 9 at most, used by the pause code", c do
    save = &Core.save_call_settings(c.scope, %{pause_reasons: &1}, @actor)
    assert Cache.settings(c.t.id).pause_reasons == ~w(break lunch meeting training other)
    assert {:ok, s} = save.(["  School   run ", "", "lunch"])
    assert s.pause_reasons == ["School run", "lunch"]

    t = %{call_settings: s, feature_codes: Core.feature_code_defaults()}
    assert %{what: {:pause, "School run"}} = Features.plan("*461", t)
    assert %{op: :reject} = Features.plan("*463", t)

    for bad <- [
          ["Tea", "tea"],
          [String.duplicate("a", 41)],
          ["a\0b"],
          Enum.map(1..10, &"r#{&1}")
        ] do
      assert {:error, cs} = save.(bad)
      assert %{pause_reasons: [_]} = errors_on(cs)
    end

    assert {:ok, %{pause_reasons: []}} = save.([])
  end

  test "the outside-line prefix (#87): checked, no number of the company starts with it; Try a number",
       c do
    save = &Core.save_call_settings(c.scope, &1, @actor)

    for bad <- ["0", "123", "9a"],
        do: assert({:error, %{errors: [outside_prefix: _]}} = save.(%{outside_prefix: bad}))

    {:ok, ext} = Core.create_extension(c.scope, %{number: "901", name: "A"}, @actor)
    assert {:error, cs} = save.(%{outside_prefix: "9"})
    assert %{outside_prefix: ["the company's numbers start with it: 901"]} = errors_on(cs)
    {:ok, _} = Core.delete_extension(c.scope, ext, @actor)

    {:ok, _} = Core.create_extension(c.scope, %{number: "101", name: "B"}, @actor)

    assert {:ok, %{outside_prefix: "9"}} =
             save.(%{outside_prefix: "9", outside_prefix_only: true})

    assert {:error, cs} = Core.create_extension(c.scope, %{number: "950", name: "C"}, @actor)
    assert %{number: ["starts with the outside-line prefix 9"]} = errors_on(cs)

    assert {:error, cs} =
             Core.save_parking(c.scope, %{enabled: true, number: "70", first_slot: 900}, @actor)

    assert %{number: [_]} = errors_on(cs)

    Cache.clear()
    allow_outside(c.scope)

    assert %{result: :needs_prefix, prefix: "9"} =
             QPBX.Telephony.explain_dial(c.scope, nil, "0501234567")

    assert %{e164: "+972501234567"} = QPBX.Telephony.explain_dial(c.scope, nil, "9 050-123-4567")
    assert %{result: :internal} = QPBX.Telephony.explain_dial(c.scope, nil, "101")
  end

  defp arg(apps, app), do: Enum.find_value(apps, fn {a, arg} -> a == app && arg end)

  test "unset, today's values; saved, audited and in the snapshot; another company keeps its own",
       %{t: t, scope: scope} do
    defaults = [
      voicemail_max_seconds: 180,
      voicemail_silence_seconds: 5,
      voicemail_pin_tries: 3,
      wakeup_tries: 4,
      wakeup_retry_minutes: 5,
      wakeup_ring_seconds: 45,
      wakeup_snooze_minutes: 10,
      click_ring_seconds: 30,
      paging_ring_seconds: 10,
      intercom_ring_seconds: 20,
      announce_max_seconds: 30,
      ivr_digit_seconds: 2,
      conference_pin_tries: 3,
      queue_retry_seconds: 3,
      queue_away_seconds: 30,
      emergency_callback_minutes: 60,
      fax_mail_sender_per_hour: 30,
      fax_mail_box_per_hour: 100
    ]

    for {field, value} <- defaults do
      assert Map.fetch!(Cache.settings(t.id), field) == value
      {least, most} = CallSettings.range(field)
      assert value in least..most
      assert {:error, cs} = Core.save_call_settings(scope, %{field => most + 1}, @actor)
      assert Map.has_key?(errors_on(cs), field)
      assert {:error, _} = Core.save_call_settings(scope, %{field => least - 1}, @actor)
    end

    QPBX.Events.subscribe(QPBX.Events.ConfigChanged)
    assert {:ok, _} = Core.save_call_settings(scope, %{"ivr_digit_seconds" => "4"}, @actor)
    tid = t.id
    assert_receive {:event, %{tenant_id: ^tid, kind: "call_settings"}}
    assert {:ok, s} = Core.save_call_settings(scope, %{conference_pin_tries: 1}, @actor)
    assert s.ivr_digit_seconds == 4

    Cache.clear()
    assert %{ivr_digit_seconds: 4, conference_pin_tries: 1} = Cache.settings(tid)
    assert Cache.settings(tenant_fixture().id).ivr_digit_seconds == 2

    assert [_, _] =
             Repo.all(from a in Core.AuditLog, where: a.action == "call_settings.update")
  end

  test "each reaches its part of a call", %{t: t, scope: scope} do
    s = %CallSettings{
      voicemail_max_seconds: 60,
      voicemail_silence_seconds: 8,
      voicemail_pin_tries: 1,
      conference_pin_tries: 1,
      ivr_digit_seconds: 4,
      paging_ring_seconds: 15
    }

    mailbox = %{id: Ecto.UUID.generate(), tenant_id: t.id, greeting_key: nil, pin_hash: nil}
    {_, menu} = VoicemailFlow.menu(mailbox, s)
    assert {_, %{step: :done}} = VoicemailFlow.next(%{"variable_qpbx_vm_pin1" => "1"}, menu)

    room = %QPBX.Core.Conference{id: "r", pin_hash: Argon2.hash_pwd_salt("4826")}
    {_, c} = ConferenceFlow.start(room, s)
    assert {_, %{step: :done}} = ConferenceFlow.next(%{"variable_qpbx_conf_pin1" => "1"}, c)

    ivr = %QPBX.Core.Ivr{timeout_seconds: 4, options: []}
    {apps, _} = IvrFlow.start(%{ivr: ivr, hops: 0}, t.id, s)
    assert arg(apps, "play_and_get_digits") =~ ~r/ 4000$/

    assert {"set", "conference_auto_outcall_timeout=15"} in Paging.apps([], "c", t.id, "1", s)

    {:ok, ext} = Core.create_extension(scope, %{number: "101", name: "A"}, @actor)
    {:ok, user_mb} = QPBX.Telephony.save_mailbox(scope, ext.id, %{pin: "4831"}, @actor)
    mb = QPBX.Telephony.Voicemail.mailbox_system(t.id, user_mb.extension_id)
    info = %{extension_number: "101", reason: "unavailable"}
    {apps, _} = VoicemailFlow.leave(mb, info, s)
    assert arg(apps, "record") =~ ~r/ 60 200 8$/

    # An emergency call's call-back, for as long as the company says.
    {:ok, _} = Core.save_call_settings(scope, %{emergency_callback_minutes: 10}, @actor)
    Cache.clear()
    EmergencyCallbacks.note(t.id, "+15550100", ext.id)
    until = Repo.one!(from c in EmergencyCallbacks, select: c.until)
    assert DateTime.diff(until, DateTime.utc_now()) in 590..600
  end
end
