defmodule QPBX.Provisioning.Poly do
  @moduledoc """
  A Poly (Polycom) phone's files (#84): VVX on UC Software 5 and 6, and Edge E on PVOS. The phone
  asks for `<mac>.cfg` (lower case; `000000000000.cfg` only when that is missing), the master
  file: its `CONFIG_FILES` name `<mac>-qpbx.cfg`, which holds the settings (`<mac>-phone.cfg` is
  reserved: the phone uploads its own changes under that name), and `CONTACTS_DIRECTORY` is here,
  where it fetches `<mac>-directory.xml`, the company phonebook (`QPBX.Provisioning.Phonebook`).
  Settings are attributes of one element (`<polycomConfig>`), values XML-escaped.

  Names and values from Poly's guides (UC Software 5.4.1 administrator guide, the UC Software
  provisioning guide of 2019, the Edge E administrator guide for PVOS 8.5) and Wazo's templates
  for UC Software 6.4; not checked on a phone:

    * the account: `reg.1.address` the login and the organization's domain (`101@<domain>`), so a
      cell's edges can be its servers 1 and 2 (`reg.1.server.N.*`, `transport` TLS, port 5061,
      `expires` 120); on a single server the domain itself; SRTP offered, not required
      (`reg.1.srtp.*`, `sec.srtp.*`); keep-alive every 20 s (`nat.keepalive.interval`)
    * voicemail: `msg.mwi.1.subscribe` the login, `callBackMode` contact, `callBack` the code
    * keys: `lineKey.reassignment.enabled` with `lineKey.N.category` `line` (index 1), `BLF`
      (index 0: the next of `attendant.resourceList.N`, each an extension with its label, in key
      order) or `unassigned`, as many as the model has (`key_count/1`); a change of keys reboots
      the phone
    * time: `tcpIpApp.sntp.gmtOffset` in seconds and summer time by the POSIX rule's week
      (`date` 1, 8, 15 or 22 for the first to fourth, `dayOfWeek.lastInMonth` for the last,
      `dayOfWeek` 1 Sunday to 7 Saturday)
    * fetching: `device.prov.*` (each with its `.set`, and `device.set`): HTTPS from here with the
      phone's own password (the phone reboots once to take them), checking once a day
      (`prov.polling.*`), the directory again on a check-sync
    * language: `lcl.ml.lang` English_United_States for an English company (Arabic's exact value
      is not known)

  shortcut: Edge B phones take another format (OBi parameters, a master file per model); they are
  not served yet. shortcut: whether the phones trust the portal's certificate authority is not
  known (Poly's own list; Let's Encrypt is not confirmed): check on the first phone.
  """
  @behaviour QPBX.Provisioning.Brand
  alias QPBX.Provisioning.{Phonebook, PosixTz, Settings}

  # Line keys a model has, its name without spaces, dashes or underscores (Wazo's model table,
  # the UC Software guide for the VVX 601, Poly's Edge E flexible line key guide with its pages).
  @keys [
    {~w(VVX150 VVX201), 2},
    {~w(VVX250), 4},
    {~w(VVX301 VVX311 VVX350), 6},
    {~w(VVX4 VVX501), 12},
    {~w(E100), 8}
  ]

  @impl true
  def files,
    do: [
      ~r/\A([0-9a-f]{12})\.cfg\z/,
      ~r/\A([0-9a-f]{12})-qpbx\.cfg\z/,
      ~r/\A([0-9a-f]{12})-directory\.xml\z/
    ]

  # "FileTransport PolycomVVX-VVX_450-UA/6.4.6.2685 Type/Application"; an Edge E's is not
  # confirmed ("PolyEdge-Edge_E450-UA/8.3.1" in its SIP messages).
  @impl true
  def user_agent, do: ~r/poly/i

  @impl true
  def content_type, do: "text/xml"

  @impl true
  def config(d, base_url, file) do
    cond do
      String.ends_with?(file, "-directory.xml") -> Phonebook.of_tenant(:poly, d.tenant)
      String.ends_with?(file, "-qpbx.cfg") -> settings_file(Settings.build(d, base_url), d)
      true -> master(Settings.build(d, base_url))
    end
  end

  @doc "How many line keys a model has that Q-PBX manages (at most 16; 16 for a model it does not know)."
  @spec key_count(String.t() | nil) :: non_neg_integer()
  def key_count(model),
    do: Settings.key_count(String.replace(model || "", ~r/[\s_-]/, ""), @keys)

  # The phone keeps its firmware: `sip.ld` is not here.
  defp master(s),
    do:
      ~s(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n) <>
        ~s(<APPLICATION APP_FILE_PATH="sip.ld" CONFIG_FILES="[PHONE_MAC_ADDRESS]-qpbx.cfg" ) <>
        ~s(CONTACTS_DIRECTORY="#{escape(s.prov_url)}"/>\n)

  defp settings_file(s, d) do
    attrs =
      account(s) ++
        keys(s.keys, key_count(d.device.model)) ++
        time(s.timezone) ++ language(s.locale) ++ fetching(s)

    [
      ~s(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<polycomConfig\n),
      for({k, v} <- attrs, do: [" ", k, ~s(="), escape(v), ~s("\n)]),
      "/>\n"
    ]
    |> IO.iodata_to_binary()
  end

  defp account(s) do
    servers =
      case s.proxies do
        {first, second} -> [first, second]
        nil -> [s.domain]
      end

    [
      {"reg.1.address", "#{s.username}@#{s.domain}"},
      {"reg.1.label", s.name},
      {"reg.1.displayName", s.name},
      {"reg.1.auth.userId", s.username},
      {"reg.1.auth.password", s.password}
    ] ++
      Enum.flat_map(Enum.with_index(servers, 1), fn {host, n} ->
        r = "reg.1.server.#{n}."

        [
          {r <> "address", host},
          {r <> "port", s.port},
          {r <> "transport", "TLS"},
          {r <> "expires", s.register_seconds}
        ]
      end) ++
      [
        {"reg.1.srtp.enable", "1"},
        {"reg.1.srtp.offer", "1"},
        {"reg.1.srtp.require", "0"},
        {"sec.srtp.enable", "1"},
        {"sec.srtp.offer", "1"},
        {"sec.srtp.require", "0"},
        {"nat.keepalive.interval", "20"},
        {"msg.mwi.1.subscribe", s.username},
        {"msg.mwi.1.callBackMode", "contact"},
        {"msg.mwi.1.callBack", s.voicemail}
      ]
  end

  # Keys Q-PBX manages, in order: a BLF key takes the next busy lamp of the resource list.
  defp keys(nil, _count), do: []

  defp keys(keys, count) do
    keys = Enum.take(keys, count)
    lamps = for {:blf, ext, label} <- keys, do: {ext, label}

    [{"lineKey.reassignment.enabled", "1"}] ++
      (keys
       |> Enum.with_index(1)
       |> Enum.flat_map(fn {key, n} ->
         {category, index} =
           case key do
             {:blf, _, _} -> {"BLF", "0"}
             :line -> {"line", "1"}
             :none -> {"unassigned", "0"}
           end

         [{"lineKey.#{n}.category", category}, {"lineKey.#{n}.index", index}]
       end)) ++
      (lamps
       |> Enum.with_index(1)
       |> Enum.flat_map(fn {{ext, label}, n} ->
         a = "attendant.resourceList.#{n}."
         [{a <> "address", ext}, {a <> "label", label}, {a <> "type", "normal"}]
       end))
  end

  @doc false
  # The organization's time zone and summer time by its POSIX rule.
  def time(rule) do
    case PosixTz.parts(rule) do
      {minutes, summer} ->
        p = "tcpIpApp.sntp."

        [{p <> "gmtOffset", minutes * 60}, {p <> "gmtOffset.overrideDHCP", "1"}] ++
          summer(p <> "daylightSavings.", summer)

      nil ->
        []
    end
  end

  defp summer(p, nil), do: [{p <> "enable", "0"}]

  defp summer(p, [start, stop]),
    do:
      [{p <> "enable", "1"}, {p <> "fixedDayEnable", "0"}] ++
        transition(p <> "start.", start) ++ transition(p <> "stop.", stop)

  # Week 5 is the last; Poly counts days from Sunday (1), POSIX from Sunday (0).
  defp transition(p, {month, week, day, hour}),
    do: [
      {p <> "month", month},
      {p <> "date", if(week == 5, do: 1, else: (week - 1) * 7 + 1)},
      {p <> "dayOfWeek", day + 1},
      {p <> "dayOfWeek.lastInMonth", if(week == 5, do: "1", else: "0")},
      {p <> "time", hour}
    ]

  defp language("en"), do: [{"lcl.ml.lang", "English_United_States"}]
  defp language(_), do: []

  defp fetching(s),
    do: [
      {"device.set", "1"},
      {"device.prov.serverType", "HTTPS"},
      {"device.prov.serverType.set", "1"},
      {"device.prov.serverName", s.prov_url},
      {"device.prov.serverName.set", "1"},
      {"device.prov.user", s.fetch_user},
      {"device.prov.user.set", "1"},
      {"device.prov.password", s.fetch_password || ""},
      {"device.prov.password.set", "1"},
      {"prov.polling.enabled", "1"},
      {"prov.polling.mode", "rel"},
      {"prov.polling.period", "86400"},
      {"voIpProt.SIP.specialEvent.checkSync.downloadDirectory", "1"}
    ]

  defp escape(v),
    do:
      v
      |> to_string()
      |> String.replace("&", "&amp;")
      |> String.replace("<", "&lt;")
      |> String.replace(">", "&gt;")
      |> String.replace(~s("), "&quot;")
      |> String.replace("\n", " ")
end
