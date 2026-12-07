defmodule QPBX.Telephony.VoicemailMenu do
  @moduledoc """
  The mailbox menu on a call (`*97`), driven by the call process like `VoicemailFlow`:
  the PIN, the counts ("you have 2 new messages, 1 saved message"), then the main menu: 1 new
  messages, 2 saved ones, 0 mailbox options, # goodbye. Each message is announced by its number,
  when it came and from whom, then played; after it 7 deletes, 9 saves, 5 repeats, # goes on
  (a new message heard is saved). After the last one: "no more messages" and the main menu.
  Mailbox options: 1 records the greeting (listen, save, record again), 2 changes the PIN
  (twice, the portal's rules), 0 back to the main menu. Pure steps: each returns the
  applications to run in order and the new state.
  """
  require Logger
  alias QPBX.Core.Scope
  alias QPBX.Telephony.{Answer, Voicemail, VoicemailFlow}

  @pin_tries 3
  @goodbye "voicemail/vm-goodbye.wav"
  @actor {:system, "voicemail menu"}

  def start(mailbox) do
    vm = %{mode: :menu, mailbox: mailbox, step: {:pin, 1}, temp: [], messages: [], record: nil}
    {Answer.apps() ++ [pin_prompt(1)], vm}
  end

  @doc "The last application finished; returns `{apps, vm}` (apps empty: nothing more to do)."
  def next(e, %{step: {:pin, n}} = vm) do
    cond do
      Voicemail.pin_ok?(vm.mailbox, e["variable_qpbx_vm_pin#{n}"]) -> intro(vm)
      n < @pin_tries -> {[play("vm-fail_auth"), pin_prompt(n + 1)], %{vm | step: {:pin, n + 1}}}
      true -> wrong_pin(vm)
    end
  end

  def next(e, %{step: :main} = vm) do
    case e["variable_qpbx_vm_main"] do
      "1" -> open(vm, "new")
      "2" -> open(vm, "saved")
      "0" -> options(vm)
      _ -> goodbye(vm)
    end
  end

  def next(e, %{step: {:message, i}} = vm),
    do: after_message(e["variable_qpbx_vm_key#{i}"], i, vm)

  def next(e, %{step: :options} = vm), do: option(e["variable_qpbx_vm_option"], vm)

  def next(_e, %{step: :greeting_recorded} = vm),
    do: {[review_prompt()], %{vm | step: :greeting_review}}

  # The greeting was recorded on the call's media server (`media`: brought back to save it).
  def next(e, %{step: :greeting_review} = vm),
    do: review(e["variable_qpbx_vm_review"], Map.put(vm, :media, e["QPBX-Media-Host"]))

  def next(e, %{step: {:new_pin, 1}} = vm), do: pin_again(e["variable_qpbx_vm_new_pin1"], vm)

  def next(e, %{step: {:new_pin, 2, first}} = vm),
    do: set_pin(first, e["variable_qpbx_vm_new_pin2"], vm)

  def next(_e, vm), do: {[], vm}

  ## The PIN and the counts

  defp pin_prompt(n),
    do:
      collect(
        "4 10 1 6000 #",
        files(["voicemail/vm-enter_pass.wav", "digits/pound.wav"]),
        "qpbx_vm_pin#{n}",
        "\\d+"
      )

  defp wrong_pin(vm) do
    Logger.warning("voicemail: wrong PIN #{@pin_tries} times for mailbox #{vm.mailbox.id}")

    {[play("vm-fail_auth"), {"playback", @goodbye}, {"hangup", "NORMAL_CLEARING"}],
     %{vm | step: :done}}
  end

  # "You have 2 new messages, 1 saved message", in the tenant's time zone from now on (dates).
  defp intro(vm) do
    messages = Voicemail.messages_system(vm.mailbox)
    tz = QPBX.Core.get_tenant!(vm.mailbox.tenant_id).timezone
    new = Enum.count(messages, &(&1.folder == "new"))
    saved = length(messages) - new
    counts = count(new, "vm-new") ++ if(saved > 0, do: count(saved, "vm-saved"), else: [])
    {main, vm} = main_menu(%{vm | messages: messages})
    {[{"set", "timezone=#{tz}"}, play("vm-you_have")] ++ counts ++ main, vm}
  end

  defp count(n, folder),
    do: [
      say_number(n),
      {"playback", files(["voicemail/#{folder}.wav", "voicemail/#{plural(n)}.wav"])}
    ]

  defp plural(1), do: "vm-message"
  defp plural(_), do: "vm-messages"

  ## The main menu and the messages

  defp main_menu(vm) do
    prompt =
      menu_prompt([
        {"vm-listen_new", "1"},
        {"vm-listen_saved", "2"},
        {"vm-advanced", "0"},
        {"vm-to_exit", "pound"}
      ])

    {[collect("1 1 3 6000 #", prompt, "qpbx_vm_main", "[120#]")], %{vm | step: :main}}
  end

  defp open(vm, folder) do
    list = Enum.filter(Voicemail.messages_system(vm.mailbox), &(&1.folder == folder))

    if list == [] do
      {main, vm} = main_menu(vm)

      {[play("vm-you_have"), say_number(0), play("vm-#{folder}"), play("vm-messages")] ++ main,
       vm}
    else
      message(%{vm | messages: list}, 0)
    end
  end

  defp message(vm, i) when i >= length(vm.messages) do
    {main, vm} = main_menu(vm)
    {[play("vm-no_more_messages") | main], vm}
  end

  defp message(vm, i) do
    msg = Enum.at(vm.messages, i)

    case VoicemailFlow.temp(vm, msg.file_key, msg.format) do
      # Audio missing from storage: skip it rather than end the session.
      {nil, vm} ->
        message(vm, i + 1)

      {path, vm} ->
        {announce(msg, i) ++ [{"playback", path}, message_prompt(msg, i)],
         %{vm | step: {:message, i}}}
    end
  end

  # "Message 1. Received today at 10:58 from 0 5 2 1 2 3 4 5 6 7."
  defp announce(msg, i) do
    from =
      case digits(msg.caller_number) do
        [] -> []
        files -> [{"playback", files(["voicemail/vm-message_from.wav" | files])}]
      end

    [
      play("vm-message_number"),
      say_number(i + 1),
      play("vm-received"),
      {"say", "en short_date_time pronounced #{DateTime.to_unix(msg.inserted_at)}"}
    ] ++ from
  end

  defp message_prompt(msg, i) do
    keys =
      [{"vm-delete_message", "7"}] ++
        if(msg.folder == "new", do: [{"vm-save_message", "9"}], else: [])

    prompt = menu_prompt(keys ++ [{"vm-repeat_message", "5"}, {"vm-play_next_message", "pound"}])
    collect("1 1 1 6000 #", prompt, "qpbx_vm_key#{i}", "[579#]")
  end

  defp after_message(key, i, vm) do
    vm = VoicemailFlow.cleanup(vm)
    msg = Enum.at(vm.messages, i)

    case key do
      "5" -> message(vm, i)
      "7" -> then_next(Voicemail.delete_system(msg), "vm-deleted", vm, i)
      "9" -> then_next(saved(msg), "vm-saved", vm, i)
      _ -> then_next(saved(msg), nil, vm, i)
    end
  end

  defp saved(%{folder: "new"} = msg), do: Voicemail.saved_system(msg)
  defp saved(_msg), do: :ok

  defp then_next(_result, said, vm, i) do
    {apps, vm} = message(vm, i + 1)
    {if(said, do: [play(said) | apps], else: apps), vm}
  end

  ## Mailbox options: the greeting and the PIN

  defp options(vm) do
    prompt =
      menu_prompt([
        {"vm-to_record_greeting", "1"},
        {"vm-change_password", "2"},
        {"vm-main_menu", "0"}
      ])

    {[collect("1 1 3 6000 #", prompt, "qpbx_vm_option", "[120]")], %{vm | step: :options}}
  end

  defp option("1", vm), do: record_greeting(vm)
  defp option("2", vm), do: {[new_pin_prompt(1)], %{vm | step: {:new_pin, 1}}}
  defp option(_key, vm), do: main_menu(vm)

  defp record_greeting(vm) do
    path = VoicemailFlow.path("wav")

    {[
       play("vm-record_greeting"),
       {"playback", "tone_stream://%(400,0,800)"},
       {"set", "playback_terminators=#"},
       {"record", "#{path} 60 200 3"}
     ], %{vm | step: :greeting_recorded, temp: [path | vm.temp], record: path}}
  end

  defp review_prompt do
    prompt =
      menu_prompt([
        {"vm-listen_to_recording", "1"},
        {"vm-save_recording", "2"},
        {"vm-rerecord", "3"}
      ])

    collect("1 1 3 6000 #", prompt, "qpbx_vm_review", "[123]")
  end

  defp review("1", vm), do: {[{"playback", vm.record}, review_prompt()], vm}
  defp review("2", vm), do: save_greeting(vm)
  defp review("3", vm), do: record_greeting(VoicemailFlow.cleanup(vm))
  defp review(_key, vm), do: options(VoicemailFlow.cleanup(%{vm | record: nil}))

  # sobelow_skip ["Traversal.FileModule"]
  # The path was made by VoicemailFlow.path/1 (temporary folder and a fresh UUID).
  defp save_greeting(vm) do
    said =
      with :ok <- QPBX.Telephony.Media.pull(vm[:media], vm.record),
           {:ok, audio} <- File.read(vm.record),
           :ok <-
             Voicemail.put_greeting(
               scope(vm),
               vm.mailbox.extension_id,
               "unavailable",
               audio,
               @actor
             ) do
        [play("vm-greeting"), play("vm-saved")]
      else
        error ->
          Logger.warning(
            "voicemail: greeting not saved for mailbox #{vm.mailbox.id}: #{inspect(error)}"
          )

          [play("vm-abort")]
      end

    {apps, vm} = options(VoicemailFlow.cleanup(%{vm | record: nil}))
    {said ++ apps, vm}
  end

  # vm-enter_new_pin already ends "followed by pound".
  defp new_pin_prompt(n),
    do: collect("4 10 1 6000 #", "voicemail/vm-enter_new_pin.wav", "qpbx_vm_new_pin#{n}", "\\d+")

  defp pin_again(pin, vm) when is_binary(pin) and pin != "",
    do: {[new_pin_prompt(2)], %{vm | step: {:new_pin, 2, pin}}}

  defp pin_again(_pin, vm), do: not_changed(vm)

  defp set_pin(pin, pin, vm) do
    case Voicemail.save_mailbox(scope(vm), vm.mailbox.extension_id, %{pin: pin}, @actor) do
      {:ok, mailbox} ->
        {apps, vm} = options(%{vm | mailbox: mailbox})
        {[play("vm-password_has_been_changed") | apps], vm}

      {:error, _} ->
        not_changed(vm)
    end
  end

  defp set_pin(_first, _second, vm), do: not_changed(vm)

  defp not_changed(vm) do
    {apps, vm} = options(vm)
    {[play("vm-password_not_valid") | apps], vm}
  end

  ## Pieces

  defp goodbye(vm),
    do: {[{"playback", @goodbye}, {"hangup", "NORMAL_CLEARING"}], %{vm | step: :done}}

  defp scope(vm), do: %Scope{kind: :tenant, tenant_id: vm.mailbox.tenant_id}

  # "To listen to new messages press 1, ..." from {prompt, key} pairs.
  defp menu_prompt(pairs),
    do:
      files(
        Enum.flat_map(pairs, fn {p, key} ->
          ["voicemail/#{p}.wav", "voicemail/vm-press.wav", "digits/#{key}.wav"]
        end)
      )

  defp collect(limits, prompt, var, valid),
    do: {"play_and_get_digits", "#{limits} #{prompt} silence_stream://250 #{var} #{valid}"}

  defp play(name), do: {"playback", "voicemail/#{name}.wav"}
  defp say_number(n), do: {"say", "en number pronounced #{n}"}
  defp files(list), do: VoicemailFlow.files(list)

  defp digits(nil), do: []

  defp digits(number),
    do: for(d <- String.graphemes(number), d =~ ~r/\A\d\z/, do: "digits/#{d}.wav")
end
