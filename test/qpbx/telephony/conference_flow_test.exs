defmodule QPBX.Telephony.ConferenceFlowTest do
  use ExUnit.Case, async: true
  alias QPBX.Core.Pin
  alias QPBX.Telephony.ConferenceFlow

  defp room(opts \\ []) do
    hash = fn pin -> pin && Argon2.hash_pwd_salt(pin) end

    %QPBX.Core.Conference{
      id: "r1",
      pin_hash: hash.(opts[:pin]),
      moderator_pin_hash: hash.(opts[:moderator_pin]),
      wait_for_moderator: Keyword.get(opts, :wait, false)
    }
  end

  defp typed(n, digits), do: %{"variable_qpbx_conf_pin#{n}" => digits}

  defp conference(apps),
    do: Enum.find_value(apps, fn {app, arg} -> app == "conference" && arg end)

  test "a room without PINs joins at once; leaving ends the call" do
    {apps, c} = ConferenceFlow.start(room())
    assert {"answer", ""} in apps
    assert conference(apps) == "qpbx-r1@qpbx"
    assert {[{"hangup", "NORMAL_CLEARING"}], _} = ConferenceFlow.next(%{}, c)
  end

  test "the moderator PIN joins as moderator, the participants' PIN as participant (waiting)" do
    r = room(pin: "4826", moderator_pin: "9371", wait: true)
    {apps, c} = ConferenceFlow.start(r)
    assert Enum.any?(apps, &match?({"play_and_get_digits", _}, &1))
    refute conference(apps)

    {apps, _} = ConferenceFlow.next(typed(1, "9371"), c)
    assert conference(apps) == "qpbx-r1@qpbx+flags{moderator}"

    {apps, _} = ConferenceFlow.next(typed(1, "4826"), c)
    assert conference(apps) == "qpbx-r1@qpbx+flags{wait-mod}"
  end

  test "three wrong PINs say so and hang up; nothing typed is wrong when the room has a PIN" do
    {_, c} = ConferenceFlow.start(room(pin: "4826"))
    {apps, c} = ConferenceFlow.next(typed(1, ""), c)
    assert {"playback", "conference/conf-bad-pin.wav"} in apps
    {_, c} = ConferenceFlow.next(typed(2, "1111"), c)
    {apps, c} = ConferenceFlow.next(typed(3, "2222"), c)
    assert {"hangup", "NORMAL_CLEARING"} in apps
    assert c.step == :done
  end

  test "with only a moderator PIN, a participant types nothing" do
    {_, c} = ConferenceFlow.start(room(moderator_pin: "9371"))
    {apps, _} = ConferenceFlow.next(typed(1, ""), c)
    assert conference(apps) == "qpbx-r1@qpbx"
    assert Pin.ok?(c.room.moderator_pin_hash, "9371")
  end
end
