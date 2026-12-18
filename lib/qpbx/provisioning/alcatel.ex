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
  alias QPBX.Provisioning.{PosixTz, Settings, VoipText}

  @impl true
  def files, do: [~r/\A([0-9a-fA-F]{12})\.cfg\z/]

  # Served for `<mac>.cfg` when no other brand's phone asked.
  @impl true
  def user_agent, do: nil

  @impl true
  def content_type, do: "text/plain"

  @impl true
  def config(d, base_url, _file) do
    s = Settings.build(d, base_url)

    VoipText.file([
      {"GLOBAL CONFIG MODULE", VoipText.time(s.timezone)},
      {"SIP CONFIG MODULE", "SIP Line List", account(s)},
      {"PHONE CONFIG MODULE", "Function Key", VoipText.keys(s.keys, 16)},
      {"AUTOUPDATE CONFIG MODULE", fetching(s)}
    ])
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

  # Keys: all sixteen once set (`VoipText.keys/2`). The phone's keys beside the screen are `Fkey1`
  # to `Fkey28` (7 a page); 17 to 28 stay the phone's own.

  # From here over HTTPS, with the device's own password.
  defp fetching(s),
    do: [
      {"Download Username", s.fetch_user},
      {"Download Password", password(s.fetch_password)},
      {"Download Server IP", s.prov_url}
    ]

  @doc false
  def time(tz), do: VoipText.time(PosixTz.rule(tz))

  defp password(nil), do: ""
  defp password(pw), do: "$EP^%39]" <> Base.encode64(pw)
end
