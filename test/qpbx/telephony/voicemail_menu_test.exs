defmodule QPBX.Telephony.VoicemailMenuTest do
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.{Core, Telephony}
  alias QPBX.Telephony.{Voice, Voicemail, VoicemailFlow}

  @actor {:system, "test"}
  @mp3 <<"ID3", 4, 0, 0, 0, 0, 0, 0>> <> :binary.copy(<<0>>, 200)
  @wav <<"RIFF", 0, 0, 0, 0, "WAVE">> <> :binary.copy(<<0>>, 200)

  setup do
    t = tenant_fixture()
    user = user_fixture(t)
    scope = Core.scope_for(user)
    {:ok, ext} = Core.create_extension(scope, %{number: "101", name: "A"}, @actor)
    {:ok, _} = Telephony.save_mailbox(scope, ext.id, %{pin: "4831"}, user)
    mb = Voicemail.mailbox_system(t.id, ext.id)
    for caller <- ["0521234567", "0529999999"], do: store(mb, caller)
    %{t: t, mb: mb, scope: scope, ext: ext}
  end

  defp store(mb, caller),
    do:
      {:ok, _} =
        Voicemail.store_system(mb, @mp3, %{
          caller_number: caller,
          duration: 3,
          format: "mp3",
          extension_number: "101",
          locale: "en"
        })

  # The menu's next step after the last application, with the channel variables it set.
  defp step(vm, vars) do
    {apps, vm} = VoicemailFlow.next(vars, vm)
    {Voice.apps(apps, "en"), vm}
  end

  defp signed_in(mb) do
    {_apps, vm} = VoicemailFlow.menu(mb)
    step(vm, %{"variable_qpbx_vm_pin1" => "4831"})
  end

  defp args(apps, app), do: for({^app, a} <- apps, do: a)

  test "after the PIN: the counts, then the main menu", %{mb: mb} do
    {apps, vm} = signed_in(mb)
    assert {"say", "en number pronounced 2"} in apps
    assert [main] = args(apps, "play_and_get_digits")

    assert main =~ "vm-listen_new.wav" and main =~ "vm-listen_saved.wav" and
             main =~ "vm-advanced.wav"

    assert main =~ "qpbx_vm_main [120#]"
    assert vm.step == :main
  end

  test "new messages: numbered, dated, from whom; 7 deletes and goes on; after the last, the main menu",
       %{t: t, mb: mb} do
    {_apps, vm} = signed_in(mb)
    {apps, vm} = step(vm, %{"variable_qpbx_vm_main" => "1"})
    assert {"set", "timezone=#{t.timezone}"} in apps
    assert {"say", "en number pronounced 1"} in apps
    assert [date] = for({"say", "en short_date_time" <> _ = a} <- apps, do: a)
    assert date =~ ~r/pronounced \d+$/

    assert Enum.any?(
             args(apps, "playback"),
             &(&1 =~ "vm-message_from.wav!digits/0.wav!digits/5.wav")
           )

    assert vm.step == {:message, 0}

    {apps, vm} = step(vm, %{"variable_qpbx_vm_key0" => "7"})
    assert hd(args(apps, "playback")) == "voicemail/vm-deleted.wav"
    assert {"say", "en number pronounced 2"} in apps
    assert vm.step == {:message, 1}

    # Going on (#): the message heard is saved; none left.
    {apps, vm} = step(vm, %{"variable_qpbx_vm_key1" => ""})
    assert "voicemail/vm-no_more_messages.wav" in args(apps, "playback")
    assert vm.step == :main
    assert [%{folder: "saved"}] = Voicemail.messages_system(mb)
  end

  test "no saved messages: says so and returns to the main menu", %{mb: mb} do
    {_apps, vm} = signed_in(mb)
    {apps, vm} = step(vm, %{"variable_qpbx_vm_main" => "2"})
    assert {"say", "en number pronounced 0"} in apps
    assert vm.step == :main
  end

  test "mailbox options: a new PIN twice (the portal's rules); a mismatch or a weak PIN is refused",
       %{mb: mb} do
    {_apps, vm} = signed_in(mb)
    {_apps, vm} = step(vm, %{"variable_qpbx_vm_main" => "0"})
    assert vm.step == :options

    {_apps, vm} = step(vm, %{"variable_qpbx_vm_option" => "2"})
    {_apps, vm} = step(vm, %{"variable_qpbx_vm_new_pin1" => "1111"})
    {apps, vm} = step(vm, %{"variable_qpbx_vm_new_pin2" => "1111"})
    assert "voicemail/vm-password_not_valid.wav" in args(apps, "playback")

    {_apps, vm} = step(vm, %{"variable_qpbx_vm_option" => "2"})
    {_apps, vm} = step(vm, %{"variable_qpbx_vm_new_pin1" => "6093"})
    {apps, vm} = step(vm, %{"variable_qpbx_vm_new_pin2" => "6094"})
    assert "voicemail/vm-password_not_valid.wav" in args(apps, "playback")

    {_apps, vm} = step(vm, %{"variable_qpbx_vm_option" => "2"})
    {_apps, vm} = step(vm, %{"variable_qpbx_vm_new_pin1" => "6093"})
    {apps, vm} = step(vm, %{"variable_qpbx_vm_new_pin2" => "6093"})
    assert "voicemail/vm-password_has_been_changed.wav" in args(apps, "playback")
    assert vm.step == :options
    assert Voicemail.pin_ok?(Voicemail.mailbox_system(mb.tenant_id, mb.extension_id), "6093")
  end

  test "mailbox options: record a greeting, listen, save it", %{mb: mb, scope: scope, ext: ext} do
    {_apps, vm} = signed_in(mb)
    {_apps, vm} = step(vm, %{"variable_qpbx_vm_main" => "0"})
    {apps, vm} = step(vm, %{"variable_qpbx_vm_option" => "1"})
    assert [record] = args(apps, "record")
    [path | _] = String.split(record, " ")
    File.write!(path, @wav)

    {apps, vm} = step(vm, %{})
    assert [review] = args(apps, "play_and_get_digits")
    assert review =~ "qpbx_vm_review [123]"
    {apps, vm} = step(vm, %{"variable_qpbx_vm_review" => "1"})
    assert path in args(apps, "playback")
    {apps, vm} = step(vm, %{"variable_qpbx_vm_review" => "2"})

    assert "file_string://voicemail/vm-greeting.wav!voicemail/vm-saved.wav" in args(
             apps,
             "playback"
           )

    assert vm.step == :options
    assert "unavailable" in Telephony.greetings(scope, ext.id)
    refute File.exists?(path)
  end
end
