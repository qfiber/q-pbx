defmodule QPBX.Provisioning.Grandstream do
  @moduledoc """
  A Grandstream phone's configuration (`cfg<mac>.xml`, the P-value XML format:
  `<gs_provision version="1"><mac>…</mac><config version="1"><P…>…</P…></config>`), which the
  phone applies without a reboot. Values are XML-escaped.

  The P-values were checked against a configuration exported from a GRP2612G (firmware
  1.0.9.78) by their current values: P271 account active, P270 account name, P47 SIP server,
  P35/P36 user and authenticate ID, P33 voicemail, P99 MWI, P32 registration interval (minutes), P130 transport (0 UDP, 2 TLS),
  P183 SRTP, P52 NAT traversal (4 auto, 2 keep-alive), P84 keep-alive interval, P212 config
  via (2 HTTPS), P237 config server, P1360 its user name. In a cell with two edges, P48 outbound
  proxy and P20047 backup outbound proxy (account 1's, as Sangoma's endpoint manager templates
  name them; an adapter's ports their own, see `QPBX.Provisioning.Ht8xx`): the SIP server stays the tenant's domain, which tells the edge the tenant. The export leaves passwords out: P34
  (SIP password) and P1361 (config server password) are Grandstream's long-standing numbers.

  Keys, time and language were found by exporting the phone's configuration before and after
  changing keys, the time zone and the language. Key n from 1 to 6 has its mode in P(1361+2n)
  (31 Line, 1 BLF, -1 None), its account in P(1362+2n) (0 Account 1), its label in P(1463+2n)
  and its value in P(1464+2n); keys 7 to 16 have the same four in a row from P23800 (key 7:
  P23800 mode, P23801 account, P23802 label, P23803 value; key 8 from P23804). P64 is the time
  zone as a POSIX rule; P1362 the language (`en`, `ar`).

  The company phonebook (#50): P330 download (3 HTTPS), P331 its path (host/path; the phone adds
  `phonebook.xml`), P332 every how many minutes, P333 replace entries edited on the phone, P6713
  and P6714 the user and password; numbers from FreePBX's Grandstream endpoint templates, which
  list them for the GRP2612 to GRP2670, not yet checked on a phone.

  An analog adapter (kind `ata`) gets its ports' accounts from `QPBX.Provisioning.Ht8xx`, with
  the same fetch settings and keep-alive (P84), and its time zone as P64 `customize` with the
  rule in P246.
  """
  alias QPBX.Provisioning.{Ht8xx, PosixTz}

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
  # An analog adapter: its ports' accounts, its time zone, fetching from here.
  def settings(%{device: %{kind: "ata"}} = d, base_url) do
    # The adapter has no Arabic; its time zone list has a self-defined entry.
    tz = PosixTz.rule(d.tenant.timezone)

    # P20713: send the fetch password unasked; the adapter waits for a challenge otherwise, and
    # within the first-fetch window none comes, so the window would stay open.
    Ht8xx.settings(d, edges()) ++
      [{"P84", "20"}, {"P20713", "1"}] ++
      fetching(d, base_url) ++ if(tz, do: [{"P64", "customize"}, {"P246", tz}], else: [])
  end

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
      # Register every 2 minutes (P32, in minutes; the phone's default is 60): a phone on TLS
      # does not notice its connection is gone when Kamailio restarts (an upgrade), and is back
      # at its next refresh, about half that (seen on an HT802: 2.5 minutes at 5).
      {"P32", "2"}
    ] ++
      proxies(edges()) ++
      fetching(d, base_url) ++
      phonebook(d, base_url) ++ time_and_language(d.tenant) ++ keys(d.device)
  end

  # A cell's edges (`QPBX_PHONE_EDGES`, site A's first): the phone registers through the first and
  # moves to the second when it does not answer. None on a single server.
  defp edges, do: Application.get_env(:qpbx, QPBX.Provisioning, [])[:edges] || []

  defp proxies([first, second | _]),
    do: [{"P48", first <> ":5061"}, {"P20047", second <> ":5061"}]

  defp proxies(_), do: []

  # From here over HTTPS, with the device's own password.
  defp fetching(d, base_url),
    do: [
      {"P212", "2"},
      {"P237", prov_path(base_url)},
      {"P1360", "phone"},
      {"P1361", d.device.prov_secret}
    ]

  # The company phonebook (#50): over HTTPS from `<path>/phonebook.xml`, every 30 minutes,
  # replacing entries edited on the phone, with the same password.
  defp phonebook(d, base_url),
    do: [
      {"P330", "3"},
      {"P331", prov_path(base_url) <> "/pb/" <> d.device.mac},
      {"P332", "30"},
      {"P333", "1"},
      {"P6713", "phone"},
      {"P6714", d.device.prov_secret}
    ]

  defp time_and_language(tenant) do
    tz = PosixTz.rule(tenant.timezone)
    lang = if tenant.locale in ["en", "ar"], do: tenant.locale

    for {p, v} <- [{"P64", tz}, {"P1362", lang}], v, do: {p, v}
  end

  # Keys Q-PBX manages: all sixteen set (a key cleared in the portal is cleared on the phone); key 1
  # stays the account's line key unless it is set. Keys never set here: the phone keeps its own.
  defp keys(%{keys_managed: false}), do: []

  defp keys(device) do
    by_position = Map.new(device.keys, &{&1.position, &1})

    Enum.flat_map(1..QPBX.Core.DeviceKey.max_position(), fn n ->
      {mode, value, label} =
        case by_position[n] do
          %{extension: ext, label: label} -> {"1", ext, label || ""}
          nil when n == 1 -> {"31", "", ""}
          nil -> {"-1", "", ""}
        end

      [mode_p, account_p, label_p, value_p] = key_params(n)
      [{mode_p, mode}, {account_p, "0"}, {label_p, label}, {value_p, value}]
    end)
  end

  # Key n's mode, account, label and value.
  defp key_params(n) when n <= 6,
    do: ["P#{1361 + 2 * n}", "P#{1362 + 2 * n}", "P#{1463 + 2 * n}", "P#{1464 + 2 * n}"]

  defp key_params(n), do: for(i <- 0..3, do: "P#{23_800 + 4 * (n - 7) + i}")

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
