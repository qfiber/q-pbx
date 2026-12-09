defmodule QPBX.Telephony.Answer do
  @moduledoc false
  # Answering before a prompt: the answer, then a second for the phone to start its audio, so
  # the prompt's first word is not cut (FreePBX waits one second too).
  def apps, do: [{"answer", ""}, {"sleep", "1000"}]

  # A number said in English ("twenty-one").
  def say_number(n), do: {"say", "en number pronounced #{n}"}

  # Digits asked with a prompt: `limits` "min max tries timeout_ms terminator", into channel
  # variable `var` when they match the regex `valid`.
  def collect(limits, prompt, var, valid),
    do: {"play_and_get_digits", "#{limits} #{prompt} silence_stream://250 #{var} #{valid}"}
end
