defmodule QPBX.Telephony.Features do
  @moduledoc """
  Feature codes dialled from a phone (`QPBX.Core.FeatureCodes`, the tenant's codes in the
  snapshot), turned into the call process's next action:

    * `voicemail` the caller's mailbox; `echo` the echo test;
    * `dnd_on`, `dnd_off`, `dnd_toggle`; `forward_*_on<number>` and `forward_*_off`:
      `%{op: :feature, change: {field, value}}` on the calling extension (the number after the
      code is an extension or a number to dial, kept E.164);
    * `pickup_any` and `pickup<extension>`: `%{op: :pickup, ext_id: id | nil}`;
    * `office_closed<code>`: a time condition's "closed now";
    * `agent_login` and `agent_pause<reason digit>`: `%{op: :agent, what: what, for: number}`, a
      queue agent logging in or out, or pausing. Either with the agent's own number after it
      (`for`) does the same: the name of its lamp, so a phone's key both shows and switches;
    * `intercom<extension>` and `page<extension>`: `{:intercom | :page, number}`, for the router
      (`QPBX.Telephony.Paging`: it needs the caller);
    * `listen<extension>`, `whisper<extension>`, `barge<extension>`: `%{op: :listen, mode, ext_id,
      number}`, joining that extension's call (`QPBX.Telephony.Listen`, #51).
    * `wakeup` (`*68`), alone or with HHMM or `0`: `%{op: :wakeup_set, digits}`, the calling
      extension's wake-up call (`QPBX.Telephony.WakeupFlow`, #52).

  Not a feature code: nil. A code with a wrong suffix: refused as unallocated.
  """
  alias QPBX.Core.Numbers
  alias QPBX.Telephony.{Cache, Router, Voice}

  @fields %{
    "forward_all" => :forward_always,
    "forward_busy" => :forward_busy,
    "forward_no_answer" => :forward_no_answer
  }

  def plan(target, %{} = t) do
    codes = Map.get(t, :feature_codes) || QPBX.Core.feature_code_defaults()

    defaults = QPBX.Core.feature_code_defaults()

    # Longest code first: a suffix code never shadows a longer exact one. A code the tenant chose
    # wins over a default that came later and is the same.
    codes
    |> Enum.sort_by(fn {name, c} -> {-String.length(c), defaults[name] == c} end)
    |> Enum.find_value(fn {name, code} -> match(name, code, target) end)
    |> case do
      nil -> nil
      {name, rest} -> action(name, rest, t)
    end
  end

  defp match(name, code, target) do
    cond do
      target == code and not QPBX.Core.feature_code_suffix?(name) ->
        {name, ""}

      QPBX.Core.feature_code_suffix?(name) and String.starts_with?(target, code) and
          target != code ->
        {name, String.replace_prefix(target, code, "")}

      # A suffix code alone (*72 without a number).
      target == code ->
        {name, ""}

      true ->
        nil
    end
  end

  defp action("voicemail", _, _), do: %{op: :voicemail_menu}
  defp action("echo", _, t), do: t |> Voice.language() |> Router.echo()
  defp action("dnd_on", _, _), do: %{op: :feature, change: {:dnd, true}}
  defp action("dnd_off", _, _), do: %{op: :feature, change: {:dnd, false}}
  defp action("dnd_toggle", _, _), do: %{op: :feature, change: {:dnd, :toggle}}

  defp action("forward_" <> _ = name, rest, t) do
    {kind, onoff} = split(name)
    field = Map.fetch!(@fields, kind)

    case {onoff, rest} do
      {"off", _} ->
        %{op: :feature, change: {field, nil}}

      {"on", rest} ->
        case target(rest, t) do
          nil -> Router.reject("UNALLOCATED_NUMBER")
          to -> %{op: :feature, change: {field, to}}
        end
    end
  end

  defp action("pickup_any", _, _), do: %{op: :pickup, ext_id: nil}

  defp action("pickup", rest, t) do
    case Router.extension(t, rest) do
      %{id: id} -> %{op: :pickup, ext_id: id}
      nil -> Router.reject("UNALLOCATED_NUMBER")
    end
  end

  defp action("office_closed", rest, t) do
    with {n, ""} <- Integer.parse(rest),
         %{} <- Enum.find(Map.get(t, :time_conditions, []), &(&1.code == n)),
         do: %{op: :toggle_time_condition, code: n},
         else: (_ -> Router.reject("UNALLOCATED_NUMBER"))
  end

  defp action("agent_login", rest, _), do: %{op: :agent, what: :login, for: rest}

  # One digit is a reason (extension numbers have two or more).
  defp action("agent_pause", <<digit>>, t) do
    case digit in ?1..?9 and Enum.at(Cache.settings(t).pause_reasons, digit - ?1) do
      reason when is_binary(reason) -> %{op: :agent, what: {:pause, reason}, for: ""}
      _ -> Router.reject("UNALLOCATED_NUMBER")
    end
  end

  defp action("agent_pause", rest, _), do: %{op: :agent, what: {:pause, nil}, for: rest}

  defp action("wakeup", rest, _), do: %{op: :wakeup_set, digits: rest}

  defp action("intercom", rest, _), do: {:intercom, rest}
  defp action("page", rest, _), do: {:page, rest}

  defp action(mode, rest, t) when mode in ~w(listen whisper barge) do
    case Router.extension(t, rest) do
      %{id: id, number: number} -> %{op: :listen, mode: mode, ext_id: id, number: number}
      nil -> Router.reject("UNALLOCATED_NUMBER")
    end
  end

  defp action(_, _, _), do: nil

  # "forward_busy_on" -> {"forward_busy", "on"}
  defp split(name) do
    [onoff | rest] = name |> String.split("_") |> Enum.reverse()
    {rest |> Enum.reverse() |> Enum.join("_"), onoff}
  end

  # Where to forward: one of the tenant's extensions, or an outside number (E.164).
  defp target("", _t), do: nil

  defp target(digits, t) do
    cond do
      Router.extension(t, digits) ->
        digits

      match?({:ok, _}, Numbers.to_e164(digits, t.rule)) ->
        elem(Numbers.to_e164(digits, t.rule), 1)

      true ->
        nil
    end
  end
end
