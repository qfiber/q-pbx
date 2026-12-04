defmodule QPBX.Telephony.VoicemailFlowTest do
  use ExUnit.Case, async: true
  alias QPBX.Telephony.VoicemailFlow

  test "the mailbox menu answers, waits a second, then asks for the PIN followed by pound" do
    {apps, _state} = VoicemailFlow.menu(%{id: "mailbox"})
    assert [{"answer", ""}, {"sleep", "1000"}, {"play_and_get_digits", args}] = apps
    assert args =~ "file_string://voicemail/vm-enter_pass.wav!digits/pound.wav "
  end
end
