defmodule QPBX.Provisioning.Yealink do
  @moduledoc """
  A Yealink phone's configuration (#82): desk phones (T3x, T4x, T5x) and DECT bases (W60B,
  W70B). The phone asks for its model's common file (`y0000000000XX.cfg`, none here: 404, and it
  goes on) and then `<mac>.cfg`, lower case, which holds everything: `#!version:1.0.0.1`, then one
  `key = value` a line.

  Names and values from Yealink's administrator guides (SIP-T2/T3/T4/T5 V86.60, IP DECT V85.20
  and V85.40), not yet checked on a phone: `account.1.sip_server.1.transport_type` 2 is TLS,
  `account.1.srtp_encryption` 1 optional, `account.1.nat.udp_update_enable` 1 keep-alive by the
  transport; `linekey.N.type` 15 line, 16 BLF, 0 none, `.line` the account (1 the first);
  `local_time.summer_time` 1 by the rule given, `dst_time_type` 1 by week, `start_time`
  `month/week/day/hour:00` with week 5 the last and day 1 Monday to 7 Sunday;
  `static.auto_provision.*` where it fetches, with the phone's own password, once a day as well.
  The company phonebook is Yealink's remote phonebook (`<YealinkIPPhoneDirectory>`,
  `QPBX.Provisioning.Phonebook`), refreshed every hour (the shortest the phone takes) and used
  for the names of callers.

  Keys: as many as the model has, at most the 16 Q-PBX manages (`key_count/1`, from the guide's
  model table: a T31 has 2, a T33 12, a T42U 15; a model it does not know gets all 16).

  A DECT base's handsets are devices sharing its MAC, each with its handset number
  (`QPBX.Core.Device`'s port): account N is handset N's, which rings on it and calls out with
  it; an account without a handset is switched off. Handsets have no line keys.
  """
  @behaviour QPBX.Provisioning.Brand
  alias QPBX.Provisioning.{PosixTz, Settings}

  # Line keys a model has, pages included (administrator guide V86.60).
  @keys [
    {~w(T57W T48U), 29},
    {~w(T54W T46U), 27},
    {~w(T53 T43U), 21},
    {~w(T42U), 15},
    {~w(T33), 12},
    {~w(T31), 2}
  ]

  # shortcut: the handsets a W70B has; a W80B system has more (see `QPBX.Core.Device`).
  @handsets 1..10

  @impl true
  def files, do: [~r/\A([0-9a-f]{12})\.cfg\z/]

  # shortcut: Yealink's guides show only the SIP User-Agent ("Yealink SIP-T46U 108.86.0.20"),
  # not the provisioning one; check its form on the first phone.
  @impl true
  def user_agent, do: ~r/yealink/i

  @impl true
  def content_type, do: "text/plain"

  @impl true
  def config(d, base_url) do
    s = Settings.build(d, base_url)

    lines =
      if dect?(d),
        do:
          Enum.flat_map(
            @handsets,
            &handset(&1, Map.new(d.ports, fn p -> {p.device.port, p} end), base_url)
          ),
        else: account(1, s) ++ keys(s.keys, key_count(d.device.model))

    ["#!version:1.0.0.1" | for({k, v} <- lines ++ common(s), do: "#{k} = #{one_line(v)}")]
    |> Enum.map_join(&(&1 <> "\n"))
  end

  @doc "How many line keys a model has that Q-PBX manages (at most 16; all 16 for one it does not know)."
  @spec key_count(String.t() | nil) :: non_neg_integer()
  def key_count(model) do
    max = QPBX.Core.DeviceKey.max_position()

    model = String.upcase(model || "")

    case Enum.find(@keys, fn {names, _} -> String.contains?(model, names) end) do
      {_, n} -> min(n, max)
      nil -> max
    end
  end

  defp dect?(d), do: not is_nil(d.device.port)

  defp handset(n, by_port, base_url) do
    case by_port[n] do
      nil ->
        [{"account.#{n}.enable", "0"}]

      p ->
        s = Settings.build(p, base_url)

        account(n, s) ++
          [
            {"handset.#{n}.name", s.name},
            {"handset.#{n}.incoming_lines", n},
            {"handset.#{n}.dial_out_lines", n},
            {"handset.#{n}.dial_out_default_line", n}
          ]
    end
  end

  # Account n over TLS with SRTP offered; a cell's edges as outbound proxy and its backup (the
  # server stays the organization's domain, which tells the edge the tenant).
  defp account(n, s) do
    a = "account.#{n}."

    [
      {a <> "enable", "1"},
      {a <> "label", s.name},
      {a <> "display_name", s.name},
      {a <> "auth_name", s.username},
      {a <> "user_name", s.username},
      {a <> "password", s.password},
      {a <> "sip_server.1.address", s.domain},
      {a <> "sip_server.1.port", s.port},
      {a <> "sip_server.1.transport_type", "2"},
      {a <> "sip_server.1.expires", s.register_seconds},
      {a <> "srtp_encryption", "1"},
      {a <> "nat.udp_update_enable", "1"},
      {a <> "nat.udp_update_time", "20"},
      {a <> "subscribe_mwi", "1"},
      {a <> "subscribe_mwi_to_vm", "1"},
      {"voice_mail.number.#{n}", s.voicemail}
    ] ++ proxies(a, s)
  end

  defp proxies(a, %{proxies: {first, second}, port: port}),
    do: [
      {a <> "outbound_proxy_enable", "1"},
      {a <> "outbound_proxy.1.address", first},
      {a <> "outbound_proxy.1.port", port},
      {a <> "outbound_proxy.2.address", second},
      {a <> "outbound_proxy.2.port", port}
    ]

  defp proxies(a, _), do: [{a <> "outbound_proxy_enable", "0"}]

  # Keys Q-PBX manages: every one the model has (a key cleared in the portal is cleared on the phone).
  defp keys(nil, _), do: []

  defp keys(keys, count) do
    keys
    |> Enum.take(count)
    |> Enum.with_index(1)
    |> Enum.flat_map(fn {key, n} ->
      {type, value, label} =
        case key do
          {:blf, ext, label} -> {"16", ext, label}
          :line -> {"15", "", ""}
          :none -> {"0", "", ""}
        end

      k = "linekey.#{n}."
      [{k <> "type", type}, {k <> "line", "1"}, {k <> "value", value}, {k <> "label", label}]
    end)
  end

  # Fetching, the phonebook, time and language: the same for every account of the device.
  defp common(s) do
    [
      {"static.auto_provision.server.url", s.prov_url <> "/"},
      {"static.auto_provision.server.username", s.fetch_user},
      {"static.auto_provision.server.password", s.fetch_password || ""},
      {"static.auto_provision.repeat.enable", "1"},
      {"static.auto_provision.repeat.minutes", "1440"},
      {"remote_phonebook.data.1.url", s.phonebook_url <> "/yealink.xml"},
      {"remote_phonebook.data.1.name", phonebook_name(s.locale)},
      {"remote_phonebook.data.1.username", s.fetch_user},
      {"remote_phonebook.data.1.password", s.fetch_password || ""},
      {"features.remote_phonebook.enable", "1"},
      {"features.remote_phonebook.flash_time", "3600"}
    ] ++ time(s.timezone) ++ language(s.locale)
  end

  defp phonebook_name("ar"), do: "دليل الهاتف"
  defp phonebook_name(_), do: "Phonebook"

  # The phone's web page has no Hebrew; its screen has Arabic and Hebrew (U and W models).
  defp language("ar"), do: [{"lang.gui", "Arabic"}, {"lang.wui", "Arabic"}]
  defp language("en"), do: [{"lang.gui", "English"}, {"lang.wui", "English"}]
  defp language(_), do: []

  @doc false
  # The organization's time zone and summer time, by the rule (not the phone's own zone list).
  def time(rule) do
    case PosixTz.parts(rule) do
      {minutes, summer} ->
        [{"local_time.time_zone", offset(minutes)}] ++ summer(summer)

      nil ->
        []
    end
  end

  defp offset(minutes) do
    sign = if minutes < 0, do: "-", else: "+"
    h = Integer.to_string(div(abs(minutes), 60))

    if rem(minutes, 60) == 0,
      do: sign <> h,
      else: sign <> h <> ":" <> String.pad_leading("#{rem(abs(minutes), 60)}", 2, "0")
  end

  defp summer(nil), do: [{"local_time.summer_time", "0"}]

  defp summer([start, stop]),
    do: [
      {"local_time.summer_time", "1"},
      {"local_time.dst_time_type", "1"},
      {"local_time.start_time", week_time(start)},
      {"local_time.end_time", week_time(stop)},
      {"local_time.offset_time", "60"}
    ]

  # POSIX counts days from Sunday (0); Yealink from Monday (1) to Sunday (7).
  defp week_time({month, week, day, hour}),
    do: "#{month}/#{week}/#{if day == 0, do: 7, else: day}/#{hour}:00"

  # A value never spans lines: a line break would start a setting of its own.
  defp one_line(v), do: v |> to_string() |> String.replace(~r/[\r\n]/, " ")
end
