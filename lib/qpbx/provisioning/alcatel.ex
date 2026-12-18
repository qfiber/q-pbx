defmodule QPBX.Provisioning.Alcatel do
  @moduledoc """
  An Alcatel SP2503G's configuration (`<mac>.cfg`, lower case, no separators), in the phone's
  own text format (`<<VOIP CONFIG FILE>>Version:2.0002`, the one Fanvil phones use): modules in
  `<...>` lines, one `Name :value` per line with the name padded to 19 characters. Only the
  settings Q-PBX manages are written; the phone keeps the rest. The phone also asks for
  `SP2503.cfg` (one file for every phone of the model) first: there is none, and it goes on.

  The names and values were read from configurations exported from one phone (firmware 1.6.0)
  before and after setting each one by hand: `SIP1 Transport` 3 is TLS (1 TCP, 0 UDP), `SIP1 TLS
  Version` 2 is TLS 1.2 (the default 0 is refused by our TLS servers), `SIP1 Media Crypto` 2 is
  SRTP. Passwords as the phone writes them (`SIP Pswd Encryption` 1): `$EP^%39]` and base64.
  Keys: `Fkey<n> Type` (0 none, 1 a memory key such as BLF, 2 a line), `Value` (a BLF key
  `<ext>@1/bc<ext>`: account 1, "BLF/NEW CALL", the number it calls) and `Title`.
  `Time Zone` counts quarter hours from UTC (8 is UTC+2, the default 32 UTC+8), with the summer
  time rule in `DST Start Mon/Week/Wday/Hour` (week 5 the last), as the POSIX rule's `Mm.w.d`.
  """
  @behaviour QPBX.Provisioning.Brand
  alias QPBX.Provisioning.{PosixTz, Settings}

  @impl true
  def files, do: [~r/\A([0-9a-fA-F]{12})\.cfg\z/]

  # Served for `<mac>.cfg` when no other brand's phone asked.
  @impl true
  def user_agent, do: nil

  @impl true
  def content_type, do: "text/plain"

  @impl true
  def config(d, base_url) do
    s = Settings.build(d, base_url)

    [
      String.pad_trailing("<<VOIP CONFIG FILE>>Version:2.0002", 61),
      "",
      "<GLOBAL CONFIG MODULE>",
      lines(rule_time(s.timezone)),
      "",
      "<SIP CONFIG MODULE>",
      "--SIP Line List--  :",
      lines(account(s)),
      "",
      keys(s.keys),
      "<AUTOUPDATE CONFIG MODULE>",
      lines(fetching(s)),
      "<<END OF FILE>>"
    ]
    |> List.flatten()
    |> Enum.map_join(&(&1 <> "\n"))
  end

  # Account 1 over TLS 1.2 with SRTP; a cell's edges as proxy and backup, on a single server the
  # organization's own name and no backup.
  defp account(s) do
    pw = password(s.password)
    {proxy, backup} = s.proxies || {s.domain, ""}
    port = Integer.to_string(s.port)

    [
      {"SIP1 Phone Number", s.username},
      {"SIP1 Display Name", s.name},
      {"SIP1 Register Addr", s.domain},
      {"SIP1 Register Port", port},
      {"SIP1 Register User", s.username},
      {"SIP1 Register Pswd", pw},
      {"SIP1 Register TTL", Integer.to_string(s.register_seconds)},
      {"SIP1 Enable Reg", "1"},
      {"SIP1 Proxy Addr", proxy},
      {"SIP1 Proxy Port", port},
      {"SIP1 Proxy User", s.username},
      {"SIP1 Proxy Pswd", pw},
      {"SIP1 BakProxy Addr", backup},
      {"SIP1 BakProxy Port", port},
      {"SIP1 Media Crypto", "2"},
      {"SIP1 Signal Port", port},
      {"SIP1 Transport", "3"},
      {"SIP1 TLS Version", "2"},
      {"SIP1 MWI Num", s.voicemail}
    ]
  end

  # Keys Q-PBX manages: all sixteen once set. The phone's keys beside the screen are `Fkey1` to
  # `Fkey28` (7 a page); 17 to 28 stay the phone's own. A BLF key is the phone's "BLF/NEW CALL":
  # `<ext>@1/bc<ext>` (account 1, then the number it calls), as the phone exported one set by hand.
  defp keys(nil), do: []

  defp keys(keys) do
    settings =
      keys
      |> Enum.with_index(1)
      |> Enum.flat_map(fn {key, n} ->
        {type, value, title} =
          case key do
            {:blf, ext, label} -> {"1", "#{ext}@1/bc#{ext}", label}
            :line -> {"2", "SIP1", ""}
            :none -> {"0", "", ""}
          end

        [{"Fkey#{n} Type", type}, {"Fkey#{n} Value", value}, {"Fkey#{n} Title", title}]
      end)

    ["<PHONE CONFIG MODULE>", "--Function Key--   :", lines(settings), ""]
  end

  # From here over HTTPS, with the device's own password.
  defp fetching(s),
    do: [
      {"Download Username", s.fetch_user},
      {"Download Password", password(s.fetch_password)},
      {"Download Server IP", s.prov_url}
    ]

  @doc false
  # The organization's time zone and summer time; nothing (the phone keeps its own) for a rule
  # this cannot express.
  def time(tz), do: rule_time(PosixTz.rule(tz))

  defp rule_time(rule) do
    with true <- is_binary(rule),
         [_, sign, h | m] <- Regex.run(~r/\A[A-Za-z]+([+-]?)(\d+)(?::(\d+))?/, rule) do
      # POSIX counts west of UTC as positive.
      minutes =
        (String.to_integer(h) * 60 + String.to_integer(List.first(m, "0"))) *
          if(sign == "-", do: 1, else: -1)

      [
        {"Time Zone", Integer.to_string(div(minutes, 15))},
        {"Time Zone Name", "UTC" <> offset(minutes)}
      ] ++ summer(rule)
    else
      _ -> []
    end
  end

  defp offset(minutes) do
    sign = if minutes < 0, do: "-", else: "+"
    h = Integer.to_string(div(abs(minutes), 60))
    if rem(minutes, 60) == 0, do: sign <> h, else: "#{sign}#{h}:#{rem(abs(minutes), 60)}"
  end

  # `Mm.w.d/hh:mm:ss` (PosixTz has moved a time past midnight to the next day).
  defp summer(rule) do
    case Regex.scan(~r/,M(\d+)\.(\d)\.(\d)\/(\d+):/, rule, capture: :all_but_first) do
      [start, stop] ->
        [{"Enable DST", "1"}, {"DST Min Offset", "60"}] ++
          transition("Start", start) ++ transition("End", stop)

      _ ->
        [{"Enable DST", "0"}]
    end
  end

  defp transition(which, [month, week, day, hour]),
    do: [
      {"DST #{which} Mon", month},
      {"DST #{which} Week", week},
      {"DST #{which} Wday", day},
      {"DST #{which} Hour", Integer.to_string(String.to_integer(hour))}
    ]

  defp password(nil), do: ""
  defp password(pw), do: "$EP^%39]" <> Base.encode64(pw)

  # A value never spans lines: a line break in a name would start a setting of its own.
  defp lines(settings),
    do:
      for(
        {k, v} <- settings,
        do: String.pad_trailing(k, 19) <> ":" <> String.replace(to_string(v), ~r/[\r\n]/, " ")
      )
end
