defmodule QPBX.Telephony.VoiceTest do
  use ExUnit.Case, async: true
  alias QPBX.Telephony.{Dialplan, Prompts, Voice}

  @sounds "/usr/share/qpbx/sounds"
  @ar @sounds <> "/ar/"

  # The recordings an application plays in Arabic or Hebrew, by name.
  defp said(apps, language \\ "ar"),
    do:
      for(
        {"playback", arg} <- Voice.apps(apps, language),
        f <- arg |> String.trim_leading("file_string://") |> String.split("!"),
        not String.starts_with?(f, "silence_stream"),
        do:
          f
          |> String.replace_prefix("#{@sounds}/#{language}/", "")
          |> String.trim_trailing(".wav")
      )

  test "a company hears its language, or English when that has no recordings" do
    assert Voice.language(nil) == "en"
    assert Voice.language(%{tenant: %{locale: "ar"}}) == "ar"
    assert Voice.language(%{tenant: %{locale: "fr"}}) == "en"
    # Its own voice language before its portal's.
    assert Voice.language(%{tenant: %{locale: "ar", voice_language: nil}}) == "ar"
    assert Voice.language(%{tenant: %{locale: "ar", voice_language: "he"}}) == "he"
    assert Voice.language(%{tenant: %{locale: "ar", voice_language: "en"}}) == "en"
    assert Voice.prompt("voicemail/vm-goodbye.wav", "en") == "voicemail/vm-goodbye.wav"
  end

  test "a time of day (a wake-up call's): the hour, the minutes, the part of the day" do
    assert said([{:clock, 7, 30}]) == ~w(hour-7 min-30 am)
    assert said([{:clock, 19, 0}], "he") == ~w(hour-7 evening)
    assert {"say", "en current_time pronounced 27000"} in Voice.apps([{:clock, 7, 30}], "en")
    assert said([{"playback", "ivr/ivr-wakeup_set_for.wav"}]) == ~w(wakeup_set_for)
  end

  test "when a snoozed wake-up call rings again: a phrase, then the minutes (#71)" do
    assert said([{:again_in, 15}]) == ~w(wakeup_snoozed_minutes n-15)
    assert said([{:again_in, 1}], "he") == ~w(wakeup_snoozed_minutes n-1)

    assert Voice.apps([{:again_in, 1}], "en") == [
             {"playback", "ivr/ivr-wakeup_snoozed_in.wav"},
             {"say", "en number pronounced 1"},
             {"playback", "time/minute.wav"}
           ]

    assert {"playback", "time/minutes.wav"} in Voice.apps([{:again_in, 10}], "en")
  end

  test "Arabic numbers: hundreds, then units before tens, each later one with \"and\"" do
    for {n, words} <- [
          {0, ~w(n-0)},
          {2, ~w(n-2)},
          {19, ~w(n-19)},
          {20, ~w(n-20)},
          {21, ~w(n-1 and-20)},
          {99, ~w(n-9 and-90)},
          {100, ~w(n-100)},
          {105, ~w(n-100 and-5)},
          {110, ~w(n-100 and-10)},
          {145, ~w(n-100 and-5 and-40)},
          {250, ~w(n-200 and-50)},
          {999, ~w(n-900 and-9 and-90)},
          {1024, ~w(n-1 n-0 n-2 n-4)}
        ],
        do: assert(Voice.number(n, "ar") == words)
  end

  test "Hebrew numbers: hundreds, tens, units, \"and\" only before the last" do
    for {n, words} <- [
          {0, ~w(n-0)},
          {12, ~w(n-12)},
          {20, ~w(n-20)},
          {45, ~w(n-40 and-5)},
          {100, ~w(n-100)},
          {105, ~w(n-100 and-5)},
          {120, ~w(n-100 and-20)},
          {145, ~w(n-100 n-40 and-5)},
          {215, ~w(n-200 and-15)},
          {1024, ~w(n-1 n-0 n-2 n-4)}
        ],
        do: assert(Voice.number(n, "he") == words)
  end

  test "when a message came, in the company's time zone" do
    now = ~U[2026-12-10 20:00:00Z]
    at = &Voice.date_time(&1, "Asia/Jerusalem", now, "ar")
    assert at.(~U[2026-12-10 12:05:00Z]) == ~w(today hour-2 min-5 pm)
    assert at.(~U[2026-12-10 10:00:00Z]) == ~w(today hour-12 pm)
    # Already today there (00:30), still the 9th in UTC.
    assert at.(~U[2026-12-09 22:30:00Z]) == ~w(today hour-12 min-30 am)
    assert at.(~U[2026-12-09 09:45:00Z]) == ~w(yesterday hour-11 min-45 am)
    assert at.(~U[2026-12-06 08:00:00Z]) == ~w(day-0 date-6 mon-12 hour-10 am)
    assert at.(~U[2026-11-28 08:00:00Z]) == ~w(day-6 date-28 mon-11 hour-10 am)
  end

  test "Hebrew names the part of the day, with its edges" do
    now = ~U[2026-12-10 20:00:00Z]
    at = &Voice.date_time(&1, "Etc/UTC", now, "he")
    assert at.(~U[2026-12-10 14:45:00Z]) == ~w(today hour-2 min-45 afternoon)
    assert at.(~U[2026-12-06 08:00:00Z]) == ~w(day-0 date-6 mon-12 hour-8 morning)

    for {hour, part} <- [
          {0, "night"},
          {4, "night"},
          {5, "morning"},
          {11, "morning"},
          {12, "noon"},
          {13, "afternoon"},
          {17, "afternoon"},
          {18, "evening"},
          {21, "evening"},
          {22, "night"}
        ],
        do: assert(List.last(at.(DateTime.new!(~D[2026-12-09], Time.new!(hour, 0, 0)))) == part)
  end

  test "sentences built in their own order" do
    assert said([{:messages, [{145, "new"}]}], "he") == ~w(vm_count_new n-100 n-40 and-5)

    assert said([{:messages, [{2, "new"}, {1, "saved"}]}]) ==
             ~w(vm_count_new n-2 vm_count_saved n-1)

    assert said([{:standing, {3, nil}}]) == ~w(queue_position n-3)
    assert said([{:standing, {3, 60_000}}]) == ~w(queue_position n-3 queue_wait_under_minute)

    assert said([{:standing, {3, 60_001}}]) == ~w(queue_position n-3 queue_wait_minutes n-2)

    # Said together, they are one recording; on their own, another.
    assert said([{"playback", "file_string://voicemail/vm-greeting.wav!voicemail/vm-saved.wav"}]) ==
             ~w(vm_greeting_saved)

    assert said([{"playback", "voicemail/vm-saved.wav"}]) == ~w(vm_saved)

    assert Voice.prompt("file_string://voicemail/vm-enter_pass.wav!digits/pound.wav", "ar") ==
             "file_string://#{@ar}vm_enter_pin.wav"
  end

  test "what is not a prompt is left alone; a room gets its language's profile, a page does not" do
    apps = [
      {"answer", ""},
      {"playback", "/run/qpbx-media/prompt-1.mp3"},
      {"conference", "page-1@page+flags{endconf}"}
    ]

    assert Voice.apps(apps, "ar") == apps

    assert Voice.apps([{"conference", "qpbx-1@qpbx+flags{wait-mod}"}], "ar") ==
             [{"conference", "qpbx-1@qpbx-ar+flags{wait-mod}"}]

    assert Voice.apps([{"conference", "qpbx-1@qpbx+flags{wait-mod}"}], "he") ==
             [{"conference", "qpbx-1@qpbx-he+flags{wait-mod}"}]
  end

  test "the echo test's voice follows its destination" do
    xml = fn lang ->
      Dialplan.xml(%{
        "Caller-Destination-Number" => Dialplan.echo_destination(lang),
        "Channel-Name" => "loopback/#{Dialplan.echo_destination(lang)}-a"
      })
    end

    assert xml.("en") =~ "ivr/ivr-echo_your_audio_back.wav"
    assert xml.("ar") =~ @ar <> "echo_test.wav"
  end

  test "an offered prompt's installed file" do
    path = "ivr/ivr-thank_you.wav"

    assert Voice.file(path, "en") ==
             "/usr/share/qpbx/sounds/en/us/callie/ivr/8000/ivr-thank_you.wav"

    assert Voice.file(path, "ar") == @ar <> "8000/thank_you.wav"
  end

  # A new prompt in the code needs its Arabic recording (and a line in Voice).
  test "every prompt the code plays, and every one offered, has an Arabic recording" do
    in_code =
      for file <- Path.wildcard("lib/qpbx/telephony/**/*.ex"),
          Path.basename(file) != "voice.ex",
          source = File.read!(file),
          [match | rest] <-
            Regex.scan(
              ~r{"(?:file_string://)?((?:ivr|voicemail|conference)/[^"#]+\.wav)"},
              source
            ) ++
              Regex.scan(~r{\{?play\("(vm-[^"#]+)"\)|\{"(vm-[a-z_]+)", "}, source),
          prompt = List.last(rest),
          do: if(match =~ ~s("vm-), do: "voicemail/#{prompt}.wav", else: prompt)

    assert length(in_code) > 50
    offered = for {path, _} <- Prompts.system(), do: path

    for prompt <- Enum.uniq(in_code ++ offered),
        # Said only together with the one after them.
        prompt not in ["voicemail/vm-enter_pass.wav", "voicemail/vm-greeting.wav"],
        do: refute(Voice.prompt(prompt, "ar") =~ ~r{(ivr|voicemail|conference)/}, prompt)
  end

  test "the package has every number, date and phrase in Arabic and Hebrew, and every prompt offered" do
    own =
      for language <- ~w(ar he),
          word <- words(language),
          do: "#{@sounds}/#{language}/8000/#{word}.wav"

    offered =
      for {path, _} <- Prompts.system(),
          language <- QPBX.Core.voice_languages(),
          do: Voice.file(path, language)

    # The same phrases in both: what one has and the other does not is a recording forgotten.
    names = fn language ->
      for f <- Path.wildcard("packaging/sounds/files/#{language}/8000/*.wav"),
          name = Path.basename(f, ".wav"),
          name not in ~w(am pm morning noon afternoon evening night),
          do: name
    end

    assert names.("he") == names.("ar")

    assert [] ==
             Enum.reject(own ++ offered, fn f ->
               File.exists?(String.replace_prefix(f, @sounds, "packaging/sounds/files"))
             end)
  end

  defp words(language) do
    dates =
      for day <- 0..400,
          time = Time.new!(rem(day, 24), rem(day, 60), 0),
          at = DateTime.new!(Date.add(~D[2026-01-01], day), time),
          do: Voice.date_time(at, "Etc/UTC", ~U[2027-02-04 12:00:00Z], language)

    Enum.uniq(Enum.flat_map(0..999, &Voice.number(&1, language)) ++ List.flatten(dates))
  end
end
