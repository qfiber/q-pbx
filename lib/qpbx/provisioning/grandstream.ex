defmodule QPBX.Provisioning.Grandstream do
  @moduledoc """
  A Grandstream phone's configuration (`cfg<mac>.xml`, the P-value XML format:
  `<gs_provision version="1"><mac>…</mac><config version="1"><P…>…</P…></config>`), which the
  phone applies without a reboot. Values are XML-escaped.

  The P-values were checked against a configuration exported from a GRP2612G (firmware
  1.0.9.78) by their current values: P271 account active, P270 account name, P47 SIP server,
  P35/P36 user and authenticate ID, P33 voicemail, P99 MWI, P32 registration interval (minutes), P130 transport (0 UDP, 2 TLS),
  P183 SRTP, P52 NAT traversal (4 auto, 2 keep-alive), P84 keep-alive interval, P212 config
  via (2 HTTPS), P237 config server, P1360 its user name. The export leaves passwords out: P34
  (SIP password) and P1361 (config server password) are Grandstream's long-standing numbers.

  shortcut: the time zone stays the phone's automatic one and keys (BLF, line) are not set yet;
  both come with task 5-3 (the key mode numbers in the export did not line up).
  """

  @doc "The XML for a device found by `QPBX.Core.provisioning_device/1`."
  @spec config(map(), String.t()) :: String.t()
  def config(d, base_url) do
    [
      ~s(<?xml version="1.0" encoding="UTF-8"?>\n<gs_provision version="1">\n),
      "  <mac>",
      d.device.mac,
      "</mac>\n  <config version=\"1\">\n",
      for({p, v} <- settings(d, base_url), do: ["    <", p, ">", escape(v), "</", p, ">\n"]),
      "  </config>\n</gs_provision>\n"
    ]
    |> IO.iodata_to_binary()
  end

  @doc false
  # Account 1 is the device's extension, over TLS with SRTP offered (spec: Grandstream defaults
  # by provisioning); NAT keep-alive every 20 s; the phone fetches from here with its own password.
  def settings(d, base_url) do
    name = d.extension.name || d.extension.number

    [
      {"P271", "1"},
      {"P270", name},
      {"P47", d.tenant.sip_domain <> ":5061"},
      {"P35", d.username},
      {"P36", d.username},
      {"P34", d.password},
      {"P3", name},
      {"P130", "2"},
      {"P183", "1"},
      {"P52", "2"},
      {"P84", "20"},
      {"P33", d.voicemail_code || "*97"},
      {"P99", "1"},
      # Register every 5 minutes (P32, in minutes; the phone's default is 60): a phone on TLS
      # does not notice its connection is gone when Kamailio restarts (an upgrade), and is back
      # at its next registration.
      {"P32", "5"},
      {"P212", "2"},
      {"P237", prov_path(base_url)},
      {"P1360", "phone"},
      {"P1361", d.device.prov_secret}
    ]
  end

  # Grandstream takes the path without the scheme ("portal.example.com/prov").
  defp prov_path(base_url), do: String.replace(base_url, ~r{\Ahttps?://}, "") <> "/prov"

  defp escape(v),
    do:
      v
      |> to_string()
      |> String.replace("&", "&amp;")
      |> String.replace("<", "&lt;")
      |> String.replace(">", "&gt;")
end
