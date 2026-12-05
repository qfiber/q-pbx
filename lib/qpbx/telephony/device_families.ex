defmodule QPBX.Telephony.DeviceFamilies do
  @moduledoc """
  Which device logins are registered over IPv6, and which over TLS, now, from Kamailio's
  registration reports (`QPBX.Edge`). A phone on IPv6 is dialled through FreeSWITCH's IPv6
  profile (`qpbx6`, its media on the service IPv6 address): FreeSWITCH offers one media address
  per call and picks IPv6 by itself only for ICE. A phone on TLS is offered SRTP (`tls?/2`): its
  keys travel in the SDP, safe only on an encrypted connection. Each login holds one
  registration (Kamailio keeps the newest), so one family per login. Logins not known here are
  dialled over IPv4 with plain RTP, as before.
  """
  use GenServer

  @table :qpbx_device_families

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil) do
    :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
    {:ok, nil}
  end

  @doc """
  A report for `login@domain`: `contact` the address it registered from ("ip:port", IPv6
  without brackets as Kamailio writes it), or nil when it is no longer registered; `proto` the
  transport it registered over ("udp", "tcp", "tls").
  """
  def contact(login, domain, contact, proto) do
    key = key(login, domain)

    if contact,
      do: :ets.insert(@table, {key, ipv6?(contact), proto == "tls"}),
      else: :ets.delete(@table, key)

    :ok
  rescue
    ArgumentError -> :ok
  end

  @doc "The FreeSWITCH profile to dial `login@domain` through."
  # shortcut: one node's memory; with several app nodes each learns from its own reports.
  def profile(login, domain) do
    case :ets.lookup(@table, key(login, domain)) do
      [{_, true, _}] -> "qpbx6"
      _ -> "qpbx"
    end
  rescue
    ArgumentError -> "qpbx"
  end

  @doc "Whether `login@domain` is registered over TLS now (calls to it offer SRTP)."
  def tls?(login, domain) do
    match?([{_, _, true}], :ets.lookup(@table, key(login, domain)))
  rescue
    ArgumentError -> false
  end

  # An IPv4 contact has one colon (before the port), an IPv6 address several.
  defp ipv6?(contact) when is_binary(contact),
    do: contact |> String.graphemes() |> Enum.count(&(&1 == ":")) > 1

  defp ipv6?(_), do: false

  defp key(login, domain), do: {String.downcase(login), String.downcase(domain)}
end
