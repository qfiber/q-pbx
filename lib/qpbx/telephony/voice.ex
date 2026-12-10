defmodule QPBX.Telephony.Voice do
  @moduledoc """
  What Q-PBX says on a call, in the company's language (its `locale`, when the `qpbx-sounds`
  package has recordings in it: `config :qpbx, :voice_languages`; English otherwise).

  The flows build their applications with the English prompts' paths, and with these where a
  sentence is built differently in each language; `apps/2` turns both into what FreeSWITCH runs,
  once, where they are sent:

    * `{:number, n}`: a number on its own;
    * `{:received, at, time_zone}`: when a message came;
    * `{:messages, [{n, "new" | "saved"}]}`: how many messages a mailbox has;
    * `{:standing, {position, wait_ms | nil}}`: a queue caller's place and estimated wait.

  Arabic is written as Arabic, not translated word for word: its recordings have their own names,
  one folder (`ar/8000/`), and numbers follow a phrase so that no word changes with them.
  FreeSWITCH's `say` knows no Arabic: numbers and dates are put together here.
  """
  alias QPBX.Telephony.VoicemailFlow

  @sounds "/usr/share/qpbx/sounds"

  # English prompts (or several said together) and the Arabic recording that says the same.
  @arabic Map.merge(
            %{
              "ivr/ivr-thank_you_for_calling.wav" => "thank_you_for_calling",
              "ivr/ivr-thank_you.wav" => "thank_you",
              "ivr/ivr-one_moment_please.wav" => "one_moment_please",
              "ivr/ivr-please_hold_while_party_contacted.wav" => "hold_while_contacted",
              "ivr/ivr-hold_connect_call.wav" => "hold_connect_call",
              "ivr/ivr-stay_on_line_call_answered_momentarily.wav" => "stay_on_line",
              "ivr/ivr-thank_you_for_holding.wav" => "thank_you_for_holding",
              "ivr/ivr-longer_than_usual_hold_times.wav" => "longer_hold_times",
              "ivr/ivr-call_being_transferred.wav" => "call_being_transferred",
              "ivr/ivr-enter_ext.wav" => "enter_ext",
              "ivr/ivr-please_enter_extension_followed_by_pound.wav" => "enter_your_ext",
              "ivr/ivr-that_was_an_invalid_entry.wav" => "invalid_entry",
              "ivr/ivr-invalid_extension_try_again.wav" => "invalid_extension",
              "ivr/ivr-please_try_again.wav" => "try_again",
              "ivr/ivr-to_repeat_these_options.wav" => "repeat_options",
              "ivr/ivr-to_return_to_previous_menu.wav" => "previous_menu",
              "ivr/ivr-for_other_options.wav" => "other_options",
              "ivr/ivr-im_sorry.wav" => "sorry",
              "ivr/ivr-not_have_permission.wav" => "not_have_permission",
              "ivr/ivr-no_route_destination.wav" => "no_route",
              "ivr/ivr-this_feature.wav!voicemail/vm-not_available.wav" =>
                "feature_not_available",
              "ivr/ivr-enabled.wav" => "enabled",
              "ivr/ivr-disabled.wav" => "disabled",
              "ivr/ivr-echo_your_audio_back.wav" => "echo_test",
              "ivr/ivr-you_are_now_logged_in.wav" => "logged_in",
              "ivr/ivr-you_are_now_logged_out.wav" => "logged_out",
              "conference/conf-enter_conf_pin.wav" => "conf_enter_pin",
              "conference/conf-bad-pin.wav" => "conf_bad_pin",
              "voicemail/vm-goodbye.wav" => "goodbye",
              "voicemail/vm-person.wav" => "vm_person",
              "voicemail/vm-not_available.wav" => "vm_not_available",
              "voicemail/vm-record_message.wav" => "vm_record_message",
              "voicemail/vm-not_available_no_voicemail.wav" => "vm_no_voicemail",
              # The Arabic one already ends "then press pound".
              "voicemail/vm-enter_pass.wav!digits/pound.wav" => "vm_enter_pin",
              "voicemail/vm-fail_auth.wav" => "vm_bad_pin",
              "voicemail/vm-listen_new.wav" => "vm_listen_new",
              "voicemail/vm-listen_saved.wav" => "vm_listen_saved",
              "voicemail/vm-advanced.wav" => "vm_options",
              "voicemail/vm-to_exit.wav" => "vm_exit",
              "voicemail/vm-press.wav" => "vm_press",
              "voicemail/vm-no_more_messages.wav" => "vm_no_more_messages",
              "voicemail/vm-message_number.wav" => "vm_message_number",
              "voicemail/vm-received.wav" => "vm_received",
              "voicemail/vm-message_from.wav" => "vm_from",
              "voicemail/vm-delete_message.wav" => "vm_delete",
              "voicemail/vm-save_message.wav" => "vm_save",
              "voicemail/vm-repeat_message.wav" => "vm_repeat",
              "voicemail/vm-play_next_message.wav" => "vm_next",
              "voicemail/vm-deleted.wav" => "vm_deleted",
              "voicemail/vm-saved.wav" => "vm_saved",
              "voicemail/vm-to_record_greeting.wav" => "vm_record_greeting_option",
              "voicemail/vm-change_password.wav" => "vm_change_pin",
              "voicemail/vm-main_menu.wav" => "vm_main_menu",
              "voicemail/vm-record_greeting.wav" => "vm_record_greeting",
              "voicemail/vm-listen_to_recording.wav" => "vm_listen_recording",
              "voicemail/vm-save_recording.wav" => "vm_save_recording",
              "voicemail/vm-rerecord.wav" => "vm_rerecord",
              "voicemail/vm-greeting.wav!voicemail/vm-saved.wav" => "vm_greeting_saved",
              "voicemail/vm-abort.wav" => "vm_greeting_failed",
              "voicemail/vm-enter_new_pin.wav" => "vm_new_pin",
              "voicemail/vm-password_has_been_changed.wav" => "vm_pin_changed",
              "voicemail/vm-password_not_valid.wav" => "vm_pin_not_changed",
              "digits/pound.wav" => "key-pound"
            },
            Map.new(0..9, &{"digits/#{&1}.wav", "n-#{&1}"})
          )
  @english Map.keys(@arabic)

  @doc "The language a company's callers hear; `tenant`: its snapshot (`Cache.tenant/1`) or nil."
  def language(%{tenant: %{locale: locale}}),
    do: if(locale in Application.fetch_env!(:qpbx, :voice_languages), do: locale, else: "en")

  def language(_), do: "en"

  @doc "The applications FreeSWITCH runs for a flow's, in `language`."
  def apps(apps, language), do: Enum.flat_map(apps, &app(&1, language))

  @doc "A prompt (or several, `file_string://a!b`) in `language`; what has no recording stays."
  # The longest match wins, so prompts said together are found before their parts.
  def prompt(text, "ar"), do: String.replace(text, @english, &arabic(@arabic[&1]))
  def prompt(text, _), do: text

  @doc "The installed file of an English prompt's path (\"ivr/ivr-x.wav\") in `language`."
  def file(path, language) do
    # One folder per sample rate: ".../ivr/8000/ivr-x.wav".
    path = path |> prompt(language) |> Path.expand(Path.join(@sounds, "en/us/callie"))
    Path.join([Path.dirname(path), "8000", Path.basename(path)])
  end

  defp arabic(name), do: "#{@sounds}/ar/#{name}.wav"

  ## Arabic

  defp app({:number, n}, "ar"), do: [play(number(n))]

  defp app({:messages, counts}, "ar"),
    do: for({n, folder} <- counts, do: play(["vm_count_#{folder}" | number(n)]))

  defp app({:received, at, tz}, "ar"), do: [play(date_time(at, tz, DateTime.utc_now()))]

  defp app({:standing, {position, wait}}, "ar") do
    wait =
      cond do
        is_nil(wait) -> []
        wait <= 60_000 -> [play(["queue_wait_under_minute"], 300)]
        true -> [play(["queue_wait_minutes" | number(minutes(wait))], 300)]
      end

    [play(["queue_position" | number(position)], 400) | wait]
  end

  # The room's own sounds: the profile's Arabic twin (conference.conf).
  defp app({"conference", arg}, "ar"),
    do: [{"conference", String.replace(arg, "@qpbx", "@qpbx-ar")}]

  ## English

  defp app({:number, n}, _), do: [{"say", "en number pronounced #{n}"}]

  # "You have 2 new messages, 1 saved message."
  defp app({:messages, counts}, _) do
    [
      {"playback", "voicemail/vm-you_have.wav"}
      | Enum.flat_map(counts, fn {n, folder} ->
          messages = if n == 1, do: "message", else: "messages"

          [
            {"say", "en number pronounced #{n}"},
            {"playback", "file_string://voicemail/vm-#{folder}.wav!voicemail/vm-#{messages}.wav"}
          ]
        end)
    ]
  end

  # "Today at 10:58."
  defp app({:received, at, tz}, _),
    do: [
      {"set", "timezone=#{tz}"},
      {"say", "en short_date_time pronounced #{DateTime.to_unix(at)}"}
    ]

  # "You are number three in line. Your estimated hold time is five minutes."
  # `ivr-you_are_number_one` is a joke recording: never use it. A breath between the music and
  # the voice.
  defp app({:standing, {position, wait}}, _) do
    [
      {"playback", "file_string://silence_stream://400!ivr/ivr-you_are_number.wav"},
      {"say", "en number pronounced #{position}"},
      {"playback", "ivr/ivr-in_line.wav"}
    ] ++ wait(wait)
  end

  defp app({name, arg}, language), do: [{name, prompt(arg, language)}]

  defp wait(nil), do: []

  defp wait(ms) when ms <= 60_000,
    do: [
      {"playback",
       "file_string://silence_stream://300!ivr/ivr-estimated_hold_time.wav!ivr/ivr-less_than.wav"},
      {"say", "en number pronounced 1"},
      {"playback", "time/minute.wav"}
    ]

  defp wait(ms),
    do: [
      {"playback", "file_string://silence_stream://300!ivr/ivr-estimated_hold_time.wav"},
      {"say", "en number pronounced #{minutes(ms)}"},
      {"playback", "time/minutes.wav"}
    ]

  defp minutes(ms), do: ceil(ms / 60_000)

  ## Arabic numbers and dates, as the names of their recordings

  @doc "A number: hundreds, units, tens, the later ones with \"and\" (145: 100, and 5, and 40)."
  # shortcut: from 1000 on the digits one by one, when something counts that far.
  def number(n) when n > 999, do: for(d <- Integer.digits(n), do: "n-#{d}")
  def number(n) when n < 20, do: ["n-#{n}"]

  def number(n) do
    rest = rem(n, 100)
    tens = if rest < 20, do: [rest], else: [rem(rest, 10), rest - rem(rest, 10)]

    [first | more] = Enum.reject([n - rest | tens], &(&1 == 0))
    ["n-#{first}" | Enum.map(more, &"and-#{&1}")]
  end

  @doc "\"Monday, the third of March, at two and five minutes, in the evening\", in the time zone `tz`."
  def date_time(at, tz, now) do
    at = DateTime.shift_zone!(at, tz)
    today = now |> DateTime.shift_zone!(tz) |> DateTime.to_date()

    day(DateTime.to_date(at), today) ++
      ["hour-#{Integer.mod(at.hour - 1, 12) + 1}"] ++
      if(at.minute == 0, do: [], else: ["min-#{at.minute}"]) ++
      [if(at.hour < 12, do: "am", else: "pm")]
  end

  defp day(date, today) do
    case Date.diff(today, date) do
      0 ->
        ["today"]

      1 ->
        ["yesterday"]

      _ ->
        [
          "day-#{Date.day_of_week(date, :sunday) - 1}",
          "date-#{date.day}",
          "mon-#{date.month}"
        ]
    end
  end

  # Recordings said one after the other, after `silence` milliseconds.
  defp play(names, silence \\ nil) do
    files = Enum.map(names, &arabic/1)
    files = if silence, do: ["silence_stream://#{silence}" | files], else: files
    {"playback", VoicemailFlow.files(files)}
  end
end
