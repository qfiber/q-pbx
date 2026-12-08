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
  alias QPBX.Provisioning.PosixTz

  @doc "The file for a device found by `QPBX.Core.provisioning_device/1`."
  @spec config(map(), String.t()) :: String.t()
  def config(d, base_url) do
    [
      String.pad_trailing("<<VOIP CONFIG FILE>>Version:2.0002", 61),
      "",
      "<GLOBAL CONFIG MODULE>",
      lines(time(d.tenant.timezone)),
      "",
      "<SIP CONFIG MODULE>",
      "--SIP Line List--  :",
      lines(account(d)),
      "",
      keys(d.device),
      "<AUTOUPDATE CONFIG MODULE>",
      lines(fetching(d, base_url)),
      "<<END OF FILE>>"
    ]
    |> List.flatten()
    |> Enum.map_join(&(&1 <> "\n"))
  end

  # Account 1 is the device's extension over TLS 1.2 with SRTP, registering every 2 minutes (as
  # the Grandstream phones, `QPBX.Provisioning.Grandstream`); a cell's edges as proxy and backup.
  defp account(d) do
    name = d.extension.name || d.extension.number
    pw = password(d.password)
    {proxy, backup} = proxies(d.tenant.sip_domain)

    [
      {"SIP1 Phone Number", d.username},
      {"SIP1 Display Name", name},
      {"SIP1 Register Addr", d.tenant.sip_domain},
      {"SIP1 Register Port", "5061"},
      {"SIP1 Register User", d.username},
      {"SIP1 Register Pswd", pw},
      {"SIP1 Register TTL", "120"},
      {"SIP1 Enable Reg", "1"},
      {"SIP1 Proxy Addr", proxy},
      {"SIP1 Proxy Port", "5061"},
      {"SIP1 Proxy User", d.username},
      {"SIP1 Proxy Pswd", pw},
      {"SIP1 BakProxy Addr", backup},
      {"SIP1 BakProxy Port", "5061"},
      {"SIP1 Media Crypto", "2"},
      {"SIP1 Signal Port", "5061"},
      {"SIP1 Transport", "3"},
      {"SIP1 TLS Version", "2"},
      {"SIP1 MWI Num", d.voicemail_code || "*97"}
    ]
  end

  # Keys Q-PBX manages, as on the Grandstream phones: all sixteen once set (a key cleared in the
  # portal is cleared on the phone), key 1 the account's line unless set. The phone's keys beside
  # the screen are `Fkey1` to `Fkey28` (7 a page); 17 to 28 stay the phone's own. Never set: none.
  # A BLF key is the phone's "BLF/NEW CALL": `<ext>@1/bc<ext>` (account 1, then the number it
  # calls), as the phone exported one set by hand.
  defp keys(%{keys_managed: false}), do: []

  defp keys(device) do
    by_position = Map.new(device.keys, &{&1.position, &1})

    settings =
      Enum.flat_map(1..QPBX.Core.DeviceKey.max_position(), fn n ->
        {type, value, title} =
          case by_position[n] do
            %{extension: ext, label: label} -> {"1", "#{ext}@1/bc#{ext}", label || ""}
            nil when n == 1 -> {"2", "SIP1", ""}
            nil -> {"0", "", ""}
          end

        [{"Fkey#{n} Type", type}, {"Fkey#{n} Value", value}, {"Fkey#{n} Title", title}]
      end)

    ["<PHONE CONFIG MODULE>", "--Function Key--   :", lines(settings), ""]
  end

  # A cell's edges (site A's first); on a single server the organization's own name, no backup.
  defp proxies(domain) do
    case Application.get_env(:qpbx, QPBX.Provisioning, [])[:edges] || [] do
      [first, second | _] -> {first, second}
      _ -> {domain, ""}
    end
  end

  # From here over HTTPS, with the device's own password.
  defp fetching(d, base_url),
    do: [
      {"Download Username", "phone"},
      {"Download Password", password(d.device.prov_secret)},
      {"Download Server IP", base_url <> "/prov"}
    ]

  @doc false
  # The organization's time zone and summer time; nothing (the phone keeps its own) for a rule
  # this cannot express.
  def time(tz) do
    with rule when is_binary(rule) <- PosixTz.rule(tz),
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
