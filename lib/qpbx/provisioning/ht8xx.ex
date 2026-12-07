defmodule QPBX.Provisioning.Ht8xx do
  @moduledoc """
  A Grandstream HT8xx analog adapter's settings (HT801, HT802): one config for the adapter, each
  port an account (`QPBX.Core.Provisioned.for_mac/1`'s `ports`). Every port gets the fax-safe
  settings (DECISIONS 2026-12-04): G.711 only, T.38 when the fax tone is heard, a fixed low jitter
  buffer, no silence suppression. A port Q-PBX has no device for is switched off.

  The P-values were read from an HT802's own settings pages (firmware 1.0.43.11), each field's
  name next to its label; port 2's by the same label as port 1's. In a cell with two edges each
  port gets the first as outbound proxy and the second as its backup, as the phones do.
  """

  # Port 1's and port 2's number for each setting.
  @ports %{
    active: {"P271", "P401"},
    server: {"P47", "P747"},
    outbound_proxy: {"P48", "P748"},
    backup_proxy: {"P2333", "P2433"},
    user: {"P35", "P735"},
    auth: {"P36", "P736"},
    password: {"P34", "P734"},
    name: {"P3", "P703"},
    # 2: TLS.
    transport: {"P130", "P830"},
    # 2: keep-alive.
    nat: {"P52", "P730"},
    # 1: enabled, not forced (a call offered without SRTP still connects).
    srtp: {"P183", "P443"},
    # Minutes.
    register_every: {"P32", "P732"},
    mwi: {"P99", "P709"},
    random_sip_port: {"P20501", "P20502"},
    random_rtp_port: {"P20505", "P20506"},
    # 0: T.38.
    fax_mode: {"P228", "P710"},
    reinvite_on_fax_tone: {"P4416", "P4417"},
    # 0: fixed; 0: low.
    jitter_type: {"P133", "P831"},
    jitter_length: {"P132", "P832"},
    vad: {"P50", "P750"},
    codecs: {~w(P57 P58 P59 P60 P61 P62 P46 P98), ~w(P757 P758 P759 P760 P761 P762 P814 P815)}
  }

  @doc """
  The settings of an adapter (`d` with its `ports`), without the provisioning ones; `edges` the
  cell's edge names, site A's first (none on a single server).
  """
  @spec settings(map(), [String.t()]) :: [{String.t(), String.t()}]
  def settings(%{ports: ports}, edges) do
    by_port = Map.new(ports, &{&1.device.port, &1})
    Enum.flat_map(1..2, &port(&1, by_port[&1], edges))
  end

  defp port(n, nil, _), do: [{p(:active, n), "0"}]

  defp port(n, d, edges) do
    name = d.extension.name || d.extension.number

    [
      active: "1",
      server: d.tenant.sip_domain <> ":5061",
      user: d.username,
      auth: d.username,
      password: d.password,
      name: name,
      transport: "2",
      nat: "2",
      srtp: "1",
      # As the phones (`QPBX.Provisioning.Grandstream`): back within a minute after Kamailio restarts.
      register_every: "2",
      mwi: "1",
      random_sip_port: "1",
      random_rtp_port: "1",
      fax_mode: "0",
      reinvite_on_fax_tone: "1",
      jitter_type: "0",
      jitter_length: "0",
      vad: "0"
    ]
    |> Kernel.++(proxies(edges))
    |> Enum.map(fn {k, v} -> {p(k, n), v} end)
    # G.711 A-law first, then u-law in every other place (no compressed codec for a fax).
    |> Kernel.++(Enum.zip(p(:codecs, n), ["8" | List.duplicate("0", 7)]))
  end

  defp proxies([first, second | _]),
    do: [outbound_proxy: first <> ":5061", backup_proxy: second <> ":5061"]

  defp proxies(_), do: []

  defp p(key, n), do: elem(@ports[key], n - 1)
end
