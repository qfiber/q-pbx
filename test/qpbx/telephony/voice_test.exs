defmodule QPBX.Telephony.VoiceTest do
  use ExUnit.Case, async: true
  alias QPBX.Telephony.{Dialplan, Prompts, Voice}

  @ar "/usr/share/qpbx/sounds/ar/"

  # The recordings an Arabic application plays, by name.
  defp said(apps),
    do:
      for(
        {"playback", arg} <- Voice.apps(apps, "ar"),
        f <- arg |> String.trim_leading("file_string://") |> String.split("!"),
        not String.starts_with?(f, "silence_stream"),
        do: f |> String.replace_prefix(@ar, "") |> String.trim_trailing(".wav")
      )

  test "a company hears its language, or English when that has no recordings" do
    assert Voice.language(nil) == "en"
    assert Voice.language(%{tenant: %{locale: "ar"}}) == "ar"
    assert Voice.language(%{tenant: %{locale: "fr"}}) == "en"
    assert Voice.prompt("voicemail/vm-goodbye.wav", "en") == "voicemail/vm-goodbye.wav"
  end

  test "numbers: hundreds, then units before tens, each later one with \"and\"" do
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
        do: assert(Voice.number(n) == words)
  end

  test "when a message came, in the company's time zone" do
    now = ~U[2026-12-10 20:00:00Z]
    at = &Voice.date_time(&1, "Asia/Jerusalem", now)
    assert at.(~U[2026-12-10 12:05:00Z]) == ~w(today hour-2 min-5 pm)
    assert at.(~U[2026-12-10 10:00:00Z]) == ~w(today hour-12 pm)
    # Already today there (00:30), still the 9th in UTC.
    assert at.(~U[2026-12-09 22:30:00Z]) == ~w(today hour-12 min-30 am)
    assert at.(~U[2026-12-09 09:45:00Z]) == ~w(yesterday hour-11 min-45 am)
    assert at.(~U[2026-12-06 08:00:00Z]) == ~w(day-0 date-6 mon-12 hour-10 am)
    assert at.(~U[2026-11-28 08:00:00Z]) == ~w(day-6 date-28 mon-11 hour-10 am)
  end

  test "sentences built in Arabic's own order" do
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

  test "what is not a prompt is left alone; a room gets the Arabic profile, a page does not" do
    apps = [
      {"answer", ""},
      {"playback", "/run/qpbx-media/prompt-1.mp3"},
      {"conference", "page-1@page+flags{endconf}"}
    ]

    assert Voice.apps(apps, "ar") == apps

    assert Voice.apps([{"conference", "qpbx-1@qpbx+flags{wait-mod}"}], "ar") ==
             [{"conference", "qpbx-1@qpbx-ar+flags{wait-mod}"}]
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

  test "the package has every Arabic number and date, and every prompt offered, in both languages" do
    words =
      Enum.flat_map(0..999, &Voice.number/1) ++
        for day <- 0..400,
            minute = rem(day, 60),
            at = DateTime.new!(Date.add(~D[2026-01-01], day), Time.new!(rem(day, 24), minute, 0)),
            word <- Voice.date_time(at, "Etc/UTC", ~U[2027-02-04 12:00:00Z]),
            do: word

    files =
      for(w <- Enum.uniq(words), do: @ar <> "8000/#{w}.wav") ++
        for {path, _} <- Prompts.system(), language <- ~w(en ar), do: Voice.file(path, language)

    missing =
      Enum.reject(files, fn f ->
        File.exists?(String.replace_prefix(f, "/usr/share/qpbx/sounds", "packaging/sounds/files"))
      end)

    assert missing == []
  end
end
