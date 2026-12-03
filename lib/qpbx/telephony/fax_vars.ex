defmodule QPBX.Telephony.FaxVars do
  @moduledoc """
  FreeSWITCH's fax variables, for faxes sent (`QPBX.Telephony.FaxDial`) and received
  (`QPBX.Telephony.Call.FaxCall`): the trunk's T.38 and ECM settings and our station id.
  """

  @doc """
  `"name=value"` settings for a trunk's fax mode and ECM. With no trunk (a fax from inside):
  T.38 accepted when the sender switches to it, never asked for; ECM on.
  """
  def for_trunk(trunk) do
    mode = trunk && trunk.fax_mode

    [
      "fax_enable_t38=#{mode != "g711"}",
      "fax_enable_t38_request=#{mode == "t38"}",
      "fax_use_ecm=#{if trunk, do: trunk.ecm, else: true}"
    ]
  end

  @doc "A number as a fax station id: digits and +, at most 20 (T.30's limit); none is empty."
  def ident(nil), do: ""

  def ident(number),
    do: number |> to_string() |> String.replace(~r/[^0-9+]/, "") |> String.slice(0, 20)
end
