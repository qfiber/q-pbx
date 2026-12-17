defmodule QPBX.Telephony.VoicemailFlow do
  @moduledoc """
  Voicemail on a call, driven by the call process: leaving a message (greeting, tone, record,
  store); the mailbox menu (`*97`) is `QPBX.Telephony.VoicemailMenu`. Pure steps: each returns the FreeSWITCH applications to run in order
  (`{app, arg}`) and the new state; the call process sends them and calls `next/2` with the
  last one's CHANNEL_EXECUTE_COMPLETE. Plain audio exists only in the temporary folder, and
  only while it plays (`cleanup/1`).
  """
  require Logger
  alias QPBX.Core.CallSettings
  alias QPBX.Storage
  alias QPBX.Telephony.{Answer, Voicemail, VoicemailMenu}

  @goodbye "voicemail/vm-goodbye.wav"

  ## Leaving a message

  @doc "`info`: caller_number, caller_name, extension_number, locale, reason (busy | unavailable)."
  def leave(mailbox, info, settings \\ %CallSettings{}) do
    vm = %{mode: :leave, mailbox: mailbox, info: info, step: :record, temp: [], record: nil}
    {greeting, vm} = greeting(vm)
    path = path("mp3")

    {Answer.apps() ++
       [
         {"playback", greeting},
         {"playback", "tone_stream://%(400,0,800)"},
         {"set", "playback_terminators=#"},
         # While it records, FreeSWITCH's record writes audio to the caller, by default faint
         # noise (record_waste_resources 1400: the divisor of its noise generator, v1.11.4
         # switch_ivr_play_say.c), which a phone's gain turned into static. A divisor above
         # 32767 makes it exact silence, still sent (NAT, SRTP phones that need a steady stream).
         {"set", "record_waste_resources=65535"},
         {"record",
          "#{path} #{settings.voicemail_max_seconds} 200 #{settings.voicemail_silence_seconds}"}
       ], %{vm | record: {path, now()}}}
  end

  defp greeting(vm) do
    case Voicemail.greeting_system(vm.mailbox, vm.info.reason) do
      nil -> {default_greeting(vm.info.extension_number), vm}
      g -> temp(vm, g.file_key, g.format)
    end
  end

  # "The person at extension 1 0 1 is not available. Record your message at the tone..."
  defp default_greeting(number) do
    digits = for d <- String.graphemes(number || ""), do: "digits/#{d}.wav"

    files(
      ["voicemail/vm-person.wav"] ++
        digits ++ ["voicemail/vm-not_available.wav", "voicemail/vm-record_message.wav"]
    )
  end

  ## The mailbox menu

  def menu(mailbox, settings \\ %CallSettings{}), do: VoicemailMenu.start(mailbox, settings)

  ## Steps

  @doc "The last application finished; returns `{apps, vm}` (apps empty: nothing more to do)."
  def next(e, %{step: :record} = vm) do
    store(vm, e)
    {[{"playback", @goodbye}, {"hangup", "NORMAL_CLEARING"}], %{vm | step: :done, record: nil}}
  end

  def next(e, %{mode: :menu} = vm), do: VoicemailMenu.next(e, vm)
  def next(_e, vm), do: {[], vm}

  ## Recording and files

  @doc "The call ended: a message being recorded is kept; temporary audio is removed."
  def hangup(%{step: :record} = vm, e) do
    store(vm, e)
    cleanup(%{vm | step: :done, record: nil})
  end

  def hangup(vm, _e), do: cleanup(vm)

  # sobelow_skip ["Traversal.FileModule"]
  # The recording path was made by path/1 (temporary folder and a fresh UUID).
  defp store(%{record: {path, started}} = vm, e) do
    seconds = duration(e, started)

    with true <- seconds >= 1,
         :ok <- QPBX.Telephony.Media.pull(e["QPBX-Media-Host"], path),
         {:ok, audio} <- File.read(path),
         true <- byte_size(audio) > 0 do
      info = Map.take(vm.info, [:caller_number, :caller_name, :extension_number, :locale])

      Voicemail.store_system(
        vm.mailbox,
        audio,
        Map.merge(info, %{duration: seconds, format: "mp3"})
      )
    else
      _ -> Logger.info("voicemail: nothing recorded for mailbox #{vm.mailbox.id}")
    end
  rescue
    err -> Logger.error("voicemail: message not stored: #{Exception.message(err)}")
  after
    File.rm(path)
  end

  defp store(_vm, _e), do: :ok

  defp duration(e, started) do
    case Integer.parse(e["variable_record_seconds"] || "") do
      {s, _} -> s
      :error -> DateTime.diff(now(), started)
    end
  end

  def cleanup(vm) do
    Enum.each(vm.temp, &Storage.discard/1)
    %{vm | temp: []}
  end

  @doc false
  def temp(vm, key, format) do
    case Storage.decrypt_to_temp(key, format) do
      {:ok, path} -> {path, %{vm | temp: [path | vm.temp]}}
      _ -> {nil, vm}
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  @doc false
  def path(ext) do
    File.mkdir_p!(Storage.temp_dir())
    Path.join(Storage.temp_dir(), "rec-#{Ecto.UUID.generate()}.#{ext}")
  end

  @doc false
  def files([one]), do: one
  def files(list), do: "file_string://" <> Enum.join(list, "!")
  defp now, do: DateTime.utc_now()
end
