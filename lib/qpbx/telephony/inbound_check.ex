defmodule QPBX.Telephony.InboundCheck do
  @moduledoc """
  "Try a caller": what the incoming call rules would do with a caller (a number as typed, or
  empty / "private" for no caller ID) calling one of the tenant's numbers (its id), or any of
  them (nil: the company's rules only), decided by the same function and snapshot as a real
  call (`QPBX.Core.inbound_decision/3`).

  Returns `%{result: :invalid}` or `%{result: :allowed | :blocked | :sent, caller, rule}`
  (`caller` the E.164 number or `:private`; `rule` nil when none matched).
  """
  alias QPBX.Core.Numbers
  alias QPBX.Telephony.Cache

  def explain(tid, did_id, typed) do
    with %{} = t <- Cache.tenant(tid),
         {:ok, caller} <- caller(typed, t.rule) do
      rule = QPBX.Core.inbound_decision(Map.get(t, :inbound_rules), did_id, caller)
      %{result: result(rule), caller: caller, rule: rule}
    else
      _ -> %{result: :invalid}
    end
  end

  defp caller(typed, rule) do
    case typed |> to_string() |> String.replace(~r/[\s\-().\/]/, "") |> String.downcase() do
      p when p in ["", "private", "anonymous"] ->
        {:ok, :private}

      number ->
        Numbers.to_e164(number, rule)
    end
  end

  defp result(nil), do: :allowed
  defp result(%{action: "allow"}), do: :allowed
  defp result(%{action: "block"}), do: :blocked
  defp result(%{action: "send"}), do: :sent
end
