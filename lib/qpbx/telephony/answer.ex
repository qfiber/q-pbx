defmodule QPBX.Telephony.Answer do
  @moduledoc false
  # Answering before a prompt: the answer, then a second for the phone to start its audio, so
  # the prompt's first word is not cut (FreePBX waits one second too).
  def apps, do: [{"answer", ""}, {"sleep", "1000"}]
end
