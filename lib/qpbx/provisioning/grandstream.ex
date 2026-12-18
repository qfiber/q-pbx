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
  @behaviour QPBX.Provisioning.Brand
  alias QPBX.Provisioning.{Ht8xx, Settings}

  @impl true
  def files, do: [~r/\Acfg([0-9a-fA-F]{12})\.xml\z/]

  @impl true
  def user_agent, do: nil

  @impl true
  def content_type, do: "text/xml"

  @impl true
  def config(d, base_url, _file) do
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
    s = Settings.build(d, base_url)
    edges = if s.proxies, do: Tuple.to_list(s.proxies), else: []

    # P20713: send the fetch password unasked; the adapter waits for a challenge otherwise, and
    # within the first-fetch window none comes, so the window would stay open.
    Ht8xx.settings(d, edges) ++
      [{"P84", "20"}, {"P20713", "1"}] ++
      fetching(s) ++ if(s.timezone, do: [{"P64", "customize"}, {"P246", s.timezone}], else: [])
  end

  # Account 1 is the device's extension (spec: Grandstream defaults by provisioning); NAT
  # keep-alive every 20 s; the phone fetches from here with its own password.
  def settings(d, base_url) do
    s = Settings.build(d, base_url)

    [
      {"P271", "1"},
      {"P270", s.name},
      {"P47", "#{s.domain}:#{s.port}"},
      {"P35", s.username},
      {"P36", s.username},
      {"P34", s.password},
      {"P3", s.name},
      {"P130", "2"},
      {"P183", "1"},
      {"P52", "2"},
      {"P84", "20"},
      {"P33", s.voicemail},
      {"P99", "1"},
      # P32 is in minutes (the phone's default 60; seen on an HT802: back 2.5 minutes after a
      # Kamailio restart at 5).
      {"P32", Integer.to_string(div(s.register_seconds, 60))}
    ] ++
      proxies(s) ++
      fetching(s) ++ phonebook(s) ++ time_and_language(s) ++ keys(s.keys)
  end

  defp proxies(%{proxies: {first, second}, port: port}),
    do: [{"P48", "#{first}:#{port}"}, {"P20047", "#{second}:#{port}"}]

  defp proxies(_), do: []

  # From here over HTTPS, with the device's own password.
  defp fetching(s),
    do: [
      {"P212", "2"},
      {"P237", no_scheme(s.prov_url)},
      {"P1360", s.fetch_user},
      {"P1361", s.fetch_password}
    ]

  # The company phonebook (#50): over HTTPS from `<path>/phonebook.xml`, every 30 minutes,
  # replacing entries edited on the phone, with the same password.
  defp phonebook(s),
    do: [
      {"P330", "3"},
      {"P331", no_scheme(s.phonebook_url)},
      {"P332", "30"},
      {"P333", "1"},
      {"P6713", s.fetch_user},
      {"P6714", s.fetch_password}
    ]

  defp time_and_language(s) do
    lang = if s.locale in ["en", "ar"], do: s.locale

    for {p, v} <- [{"P64", s.timezone}, {"P1362", lang}], v, do: {p, v}
  end

  # Keys Q-PBX manages: all sixteen set (a key cleared in the portal is cleared on the phone).
  defp keys(nil), do: []

  defp keys(keys) do
    keys
    |> Enum.with_index(1)
    |> Enum.flat_map(fn {key, n} ->
      {mode, value, label} =
        case key do
          {:blf, ext, label} -> {"1", ext, label}
          :line -> {"31", "", ""}
          :none -> {"-1", "", ""}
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
  defp no_scheme(url), do: String.replace(url, ~r{\Ahttps?://}, "")

  defp escape(v),
    do:
      v
      |> to_string()
      |> String.replace("&", "&amp;")
      |> String.replace("<", "&lt;")
      |> String.replace(">", "&gt;")
end
