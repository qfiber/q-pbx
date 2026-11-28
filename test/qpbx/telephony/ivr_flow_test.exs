defmodule QPBX.Telephony.IvrFlowTest do
  use ExUnit.Case, async: true
  alias QPBX.Core.Ivr
  alias QPBX.Telephony.IvrFlow

  defp ivr(opts \\ []) do
    struct(
      Ivr,
      Keyword.merge(
        [
          id: "ivr-main",
          system_prompt: "ivr/ivr-thank_you_for_calling.wav",
          timeout_seconds: 4,
          attempts: 2,
          direct_dial: false,
          options: [
            %Ivr.Option{key: "1", type: "extension", id: "ext-102"},
            %Ivr.Option{key: "#", type: "ivr", id: "ivr-sub"}
          ],
          timeout_type: "voicemail",
          timeout_id: "ext-102",
          invalid_type: nil
        ],
        opts
      )
    )
  end

  @tenant %{extensions: [%{id: "ext-103", number: "103"}]}

  defp start(i \\ ivr()), do: IvrFlow.start(%{ivr: i, hops: 2}, "t1")
  defp pressed(st, digits), do: %{"variable_qpbx_ivr#{st.attempt}" => digits}

  test "answers and plays the greeting while collecting one key, no terminator" do
    {apps, _st} = start()
    assert [{"answer", ""}, {"sleep", _}, {"play_and_get_digits", args}] = apps

    assert args ==
             "1 1 1 4000 none ivr/ivr-thank_you_for_calling.wav silence_stream://250 qpbx_ivr1 [0-9*#]+ 2000"
  end

  test "a key with an option goes to its destination with fresh hops; # works as a key" do
    {_, st} = start()

    assert {:route, %{type: "extension", id: "ext-102"}, 0} =
             IvrFlow.next(pressed(st, "1"), st, @tenant)

    assert {:route, %{type: "ivr", id: "ivr-sub"}, 0} =
             IvrFlow.next(pressed(st, "#"), st, @tenant)
  end

  test "direct dial: up to six digits, an extension's number rings it" do
    {apps, st} = start(ivr(direct_dial: true))
    assert {"play_and_get_digits", "1 6 1 " <> _} = List.last(apps)

    assert {:route, %{type: "extension", id: "ext-103"}, 0} =
             IvrFlow.next(pressed(st, "103"), st, @tenant)

    # Off, the same digits are an invalid entry.
    {_, st} = start()

    assert {:apps, [{"playback", "ivr/ivr-that_was_an_invalid_entry.wav"}, _], _} =
             IvrFlow.next(pressed(st, "103"), st, @tenant)
  end

  test "nothing pressed: the greeting again, then the timeout destination with one more hop" do
    {_, st} = start()

    assert {:apps, [{"play_and_get_digits", args}], st} =
             IvrFlow.next(pressed(st, ""), st, @tenant)

    assert args =~ "qpbx_ivr2"

    assert {:route, %{type: "voicemail", id: "ext-102"}, 3} =
             IvrFlow.next(pressed(st, nil), st, @tenant)
  end

  test "wrong keys until the attempts run out, no invalid destination: goodbye" do
    {_, st} = start()
    {:apps, _, st} = IvrFlow.next(pressed(st, "9"), st, @tenant)

    assert {:apps,
            [
              {"playback", "ivr/ivr-that_was_an_invalid_entry.wav"},
              {"playback", "voicemail/vm-goodbye.wav"},
              {"hangup", "NORMAL_CLEARING"}
            ], _} = IvrFlow.next(pressed(st, "9"), st, @tenant)
  end

  test "the menu's own wrong-key message plays before the menu again" do
    {_, st} = start(ivr(invalid_system_prompt: "ivr/ivr-im_sorry.wav"))

    assert {:apps, [{"playback", "ivr/ivr-im_sorry.wav"}, {"play_and_get_digits", _}], _} =
             IvrFlow.next(pressed(st, "7"), st, @tenant)
  end

  test "a menu inside a menu replays itself on a wrong key, not the outer menu" do
    inner = ivr(id: "ivr-sub", system_prompt: "ivr/ivr-thank_you.wav", options: [])
    {_, st} = start(inner)

    assert {:apps, [_, {"play_and_get_digits", args}], _} =
             IvrFlow.next(pressed(st, "4"), st, @tenant)

    assert args =~ " ivr/ivr-thank_you.wav "
  end

  test "a system prompt not on the offered list is never played" do
    {apps, _} = start(ivr(system_prompt: "../../etc/passwd"))
    assert {"play_and_get_digits", args} = List.last(apps)
    assert args =~ " silence_stream://1000 "
  end
end
