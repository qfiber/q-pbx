defmodule QPBX.Telephony.DialplanTest do
  use ExUnit.Case, async: false
  alias QPBX.Telephony.Dialplan

  setup do
    old = Application.get_env(:qpbx, QPBX.Telephony, [])
    on_exit(fn -> Application.put_env(:qpbx, QPBX.Telephony, old) end)
    %{old: old}
  end

  defp request(dest, channel),
    do: %{"Caller-Destination-Number" => dest, "Channel-Name" => channel}

  test "every call is parked; our own loopback to the echo destination gets the echo test" do
    assert Dialplan.xml(request("101", "sofia/qpbx/x")) =~ ~s(application="park")
    echo = Dialplan.xml(request("qpbx-echo-en", "loopback/qpbx-echo-en-a"))
    assert echo =~ ~s(application="echo")
    assert echo =~ "ivr/ivr-echo_your_audio_back.wav"
    assert Dialplan.xml(request("qpbx-echo-en", "sofia/qpbx/x")) =~ ~s(application="park")
  end
end
