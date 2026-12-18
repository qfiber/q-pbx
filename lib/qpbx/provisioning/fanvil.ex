defmodule QPBX.Provisioning.Fanvil do
  @moduledoc """
  A Fanvil phone's configuration (#83): X series and V61 to V65, in Fanvil's text format
  (`QPBX.Provisioning.VoipText`, shared with the Alcatel SP2503G). The phone asks for
  `<mac>.cfg`, lower case; its model's common file is switched off (`Download CommonConf` 0).

  Names and values from Fanvil's templates in three maintained open-source provisioning systems
  (NethVoice's Tancredi, Wazo's provd, FusionPBX; Fanvil's own documents were offline), the same
  names the Alcatel exported where both have them; not checked on a Fanvil phone. The account over
  TLS 1.2 (`SIP1 Transport` 3, `SIP1 TLS Version` 2) with SRTP (`SIP1 Media Crypto` 2),
  registering every 2 minutes, keep-alive every 20 s (`SIP1 NAT UDPUpdate` 2); a cell's edges as
  proxy and backup proxy; `*97` for voicemail; the SIP password in clear (`SIP Pswd Encryption`
  0, as the templates write it: the file only goes out over HTTPS to the phone itself). Fetching:
  `Download Server IP` the whole address (as on the Alcatel), HTTPS (`Download Protocol` 5), its
  own password, once a day (`Download Mode` 2, `Download Interval` 24 hours). Language: English
  (`Language` 0) only: the code for Arabic is not known. Keys as on the Alcatel, as many as the
  model has (`key_count/1`).

  shortcut: no company phonebook; the text format's names for it are not known (the templates
  leave its section empty). Add it once a Fanvil's exported configuration shows them.
  shortcut: the V66 and V67 use another module layout; they get this file, unchecked.
  """
  @behaviour QPBX.Provisioning.Brand
  alias QPBX.Provisioning.{Settings, VoipText}

  # Programmable keys a model has, pages included (NethVoice's model table). An X301 has none.
  @keys [
    {~w(X1S X3SG X3S), 2},
    {~w(X3U X303), 3},
    {~w(X301), 0},
    {~w(V61), 12}
  ]

  @impl true
  def files, do: [~r/\A([0-9a-f]{12})\.cfg\z/]

  # "Fanvil X4U 2.12.20 0c383e1a2b3c" (Wazo's provd).
  @impl true
  def user_agent, do: ~r/fanvil/i

  @impl true
  def content_type, do: "text/plain"

  @impl true
  def config(d, base_url, _file) do
    s = Settings.build(d, base_url)

    VoipText.file([
      {"GLOBAL CONFIG MODULE",
       [{"SIP Pswd Encryption", "0"}] ++ language(s.locale) ++ VoipText.time(s.timezone)},
      {"SIP CONFIG MODULE", "SIP Line List", account(s)},
      {"PHONE CONFIG MODULE", "Function Key", VoipText.keys(s.keys, key_count(d.device.model))},
      {"AUTOUPDATE CONFIG MODULE", fetching(s)}
    ])
  end

  @doc "How many function keys a model has that Q-PBX manages (at most 16; 16 for a model it does not know)."
  @spec key_count(String.t() | nil) :: non_neg_integer()
  def key_count(model), do: Settings.key_count(model, @keys)

  defp language("en"), do: [{"Language", "0"}]
  defp language(_), do: []

  defp account(s) do
    {proxy, backup} = s.proxies || {s.domain, ""}
    port = Integer.to_string(s.port)

    [
      {"SIP1 Phone Number", s.username},
      {"SIP1 Display Name", s.name},
      {"SIP1 Register Addr", s.domain},
      {"SIP1 Register Port", port},
      {"SIP1 Register User", s.username},
      {"SIP1 Register Pswd", s.password},
      {"SIP1 Register TTL", Integer.to_string(s.register_seconds)},
      {"SIP1 Enable Reg", "1"},
      {"SIP1 Proxy Addr", proxy},
      {"SIP1 Proxy Port", port},
      {"SIP1 Proxy User", s.username},
      {"SIP1 Proxy Pswd", s.password},
      {"SIP1 BakProxy Addr", backup},
      {"SIP1 BakProxy Port", port},
      {"SIP1 Signal Port", port},
      {"SIP1 Transport", "3"},
      {"SIP1 TLS Version", "2"},
      {"SIP1 Media Crypto", "2"},
      {"SIP1 NAT UDPUpdate", "2"},
      {"SIP1 UDPUpdate TTL", "20"},
      {"SIP1 MWI Num", s.voicemail}
    ]
  end

  defp fetching(s),
    do: [
      {"Download Username", s.fetch_user},
      {"Download Password", s.fetch_password || ""},
      {"Download Server IP", s.prov_url},
      {"Download Protocol", "5"},
      {"Download Mode", "2"},
      {"Download Interval", "24"},
      {"Download CommonConf", "0"},
      {"Download DeviceConf", "1"}
    ]
end
