defmodule QPBX.Telephony.IvrFlow do
  @moduledoc """
  An IVR menu (`QPBX.Core.Ivr`) on a call, driven by the call process like `VoicemailFlow`:
  `start/2` answers and plays the greeting while collecting keys; `next/3` takes the
  collection's CHANNEL_EXECUTE_COMPLETE and returns more applications (`{:apps, apps, state}`)
  or where to send the call (`{:route, destination, hops}`).

  A key with an option goes to its destination (hops start again: a person pressed it); with
  `direct_dial`, an extension's number rings it. Nothing pressed, or no such option, plays the
  greeting again (after the menu's wrong-key message, else "that was an invalid entry") up to
  `attempts` times; then the
  `timeout_*` or `invalid_*` destination (hops + 1), or goodbye. Typed digits end after two
  seconds (the company's setting) without a key. A tenant's prompt is decrypted into the temporary folder while the
  menu runs (`cleanup/1`).
  """
  alias QPBX.Core.{CallSettings, Scope}
  alias QPBX.Storage
  alias QPBX.Telephony.{Answer, Cache, Prompts}

  @invalid "ivr/ivr-that_was_an_invalid_entry.wav"
  @goodbye "voicemail/vm-goodbye.wav"

  @doc "`greeting` in the action: a recording played instead of the menu's own (`QPBX.Reach`)."
  def start(%{ivr: ivr, hops: hops} = action, tenant_id, settings \\ %CallSettings{}) do
    {own, temp} = own_greeting(action[:greeting], tenant_id)
    {greeting, temp} = if own, do: {own, temp}, else: greeting(ivr, tenant_id)

    {invalid, temp2} =
      sound(ivr.invalid_prompt_id, ivr.invalid_system_prompt, tenant_id, @invalid)

    st = %{
      ivr: ivr,
      hops: hops,
      attempt: 1,
      digit_ms: settings.ivr_digit_seconds * 1000,
      greeting: greeting,
      invalid: invalid,
      temp: temp ++ temp2
    }

    {Answer.apps() ++ [collect(st)], st}
  end

  defp own_greeting(nil, _tid), do: {nil, []}
  defp own_greeting(id, tid), do: sound(id, nil, tid, nil)

  defp greeting(ivr, tid),
    do: sound(ivr.prompt_id, ivr.system_prompt, tid, "silence_stream://1000")

  @doc "`tenant`: the tenant snapshot (its extensions, for direct dial)."
  def next(e, st, tenant) do
    ivr = st.ivr

    case pressed(e, st) do
      nil ->
        again(st, [], :timeout)

      digits ->
        option = Enum.find(ivr.options, &(&1.key == digits))
        ext = ivr.direct_dial && Cache.extension(tenant, :number, digits)

        cond do
          option -> {:route, %{type: option.type, id: option.id, number: option.number}, 0}
          ext -> {:route, %{type: "extension", id: ext.id, number: nil}, 0}
          true -> again(st, [{"playback", st.invalid}], :invalid)
        end
    end
  end

  @doc "The keys just collected, or nil."
  def pressed(e, st) do
    case e["variable_qpbx_ivr#{st.attempt}"] do
      "" -> nil
      digits -> digits
    end
  end

  def cleanup(st) do
    Enum.each(st.temp, &Storage.discard/1)
    %{st | temp: []}
  end

  defp again(%{attempt: n, ivr: %{attempts: max}} = st, before, _why) when n < max do
    st = %{st | attempt: n + 1}
    {:apps, before ++ [collect(st)], st}
  end

  defp again(%{ivr: ivr} = st, before, why) do
    {type, id, number} =
      if why == :timeout,
        do: {ivr.timeout_type, ivr.timeout_id, ivr.timeout_number},
        else: {ivr.invalid_type, ivr.invalid_id, ivr.invalid_number}

    if type,
      do: {:route, %{type: type, id: id, number: number}, st.hops + 1},
      else: {:apps, before ++ [{"playback", @goodbye}, {"hangup", "NORMAL_CLEARING"}], st}
  end

  # One try per attempt: the call process counts attempts itself, so it can tell a timeout
  # from a wrong key. No terminator, so # can be an option.
  defp collect(st) do
    ivr = st.ivr
    max = if ivr.direct_dial, do: 6, else: 1

    {"play_and_get_digits",
     "1 #{max} 1 #{ivr.timeout_seconds * 1000} none #{st.greeting} silence_stream://250 " <>
       "qpbx_ivr#{st.attempt} [0-9*#]+ #{st.digit_ms}"}
  end

  # A tenant prompt (decrypted for this menu), an offered system prompt, or `default`.
  defp sound(id, _system, tid, default) when is_binary(id) do
    scope = %Scope{kind: :tenant, tenant_id: tid}

    with %{} = p <- Prompts.get(scope, id),
         {:ok, path} <- Storage.decrypt_to_temp(p.file_key, p.format) do
      {path, [path]}
    else
      _ -> {default, []}
    end
  end

  defp sound(_id, system, _tid, default) when is_binary(system),
    do: if(Prompts.system?(system), do: {system, []}, else: {default, []})

  defp sound(_id, _system, _tid, default), do: {default, []}
end
