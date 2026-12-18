defmodule QPBX.Provisioning.Cisco do
  @moduledoc """
  A Cisco phone on multiplatform firmware (MPP, #85): 6800, 7800, 8800 and 9800 series;
  enterprise (CUCM) firmware is out of scope. The phone's own first file is named by its model
  (`Profile_Rule` `/$PSN.xml`), so it is pointed at `https://<portal>/prov/$MA.xml` (`<mac>.xml`,
  lower case) by hand or by DHCP; that file sets `Profile_Rule` to itself with the phone's own
  password (`[--uid … --pwd …]`), so later fetches carry it.

  Cisco's flat XML (`<flat-profile>`, one element per setting, a line's number as a suffix:
  `User_ID_1_`; `ua="na"` keeps the phone's user from changing it). Names and values from Cisco's
  administration guide for 6800, 7800 and 8800 MPP phones and its 7800 provisioning guide, and the
  MPP templates of Wazo and FusionPBX; not checked on a phone:

    * line 1: `User_ID_1_`, `Auth_ID_1_`, `Password_1_`, `Proxy_1_` the organization's domain and
      port 5061, `SIP_Transport_1_` TLS, `Register_Expires_1_` 120, SRTP optional
      (`Secure_Call_Option_1_`), keep-alive (`NAT_Keep_Alive_Enable_1_`, every 20 s); in a cell its
      edges as `Outbound_Proxy_1_` and `Alternate_Outbound_Proxy_1_`
    * voicemail: `Voice_Mail_Number` (one for the phone) and `Voice_Mail_Enable_1_`
    * keys: `Extension_N_` 1 for the line, `Disabled` for the others, a BLF key's
      `Extended_Function_N_` `fnc=blf+sd;sub=<ext>@$PROXY;nme=<label>` with `Short_Name_N_` its
      label; as many as the model has (`key_count/1`)
    * the company phonebook as an XML directory service (`XML_Directory_Service_*`,
      `XML_User_Name` and `XML_Password` the phone's own), in Cisco's `<CiscoIPPhoneDirectory>`
    * time: `Time_Zone` (`GMT+02:00`) and `Daylight_Saving_Time_Rule`
      (`start=<month>/<day>/<weekday>/<hour>`: weekday 1 Monday to 7 Sunday on or after the day,
      day -1 the last)
    * fetching: once a day (`Resync_Periodic`), and on a check-sync (`Resync_From_SIP`)

  shortcut: the phonebook is one page (Cisco's directory pages hold 32 entries); a longer one
  needs pages. shortcut: not known whether the 9800 series takes the XML directory, whether
  the phones trust the portal's certificate authority (Let's Encrypt), or whether they get
  message lights without subscribing: check on the first phone.
  """
  @behaviour QPBX.Provisioning.Brand
  alias QPBX.Provisioning.{PosixTz, Settings}

  # Line keys a model has (Cisco's data sheets for the 6800 and 9800, Wazo's table for the others).
  @keys [
    {~w(6821 7821), 2},
    {~w(6841 6851 6861 7841 9841), 4},
    {~w(6871 9851), 6},
    {~w(7811 7832), 0},
    {~w(8811 8841 8845 8851 8861 8865 9861), 10}
  ]

  @impl true
  def files, do: [~r/\A([0-9a-f]{12})\.xml\z/]

  # "Cisco-CP-8851-3PCC/11.3.7 (00562b043615)"; a 9800's is not confirmed.
  @impl true
  def user_agent, do: ~r/cisco/i

  @impl true
  def content_type, do: "text/xml"

  @impl true
  def config(d, base_url, _file) do
    s = Settings.build(d, base_url)

    settings =
      account(s) ++
        keys(s.keys, key_count(d.device.model)) ++
        directory(s) ++ time(s.timezone) ++ fetching(s)

    [
      ~s(<?xml version="1.0" encoding="UTF-8"?>\n<flat-profile>\n),
      for({k, v} <- settings, do: ["  <", k, ~s( ua="na">), escape(v), "</", k, ">\n"]),
      "</flat-profile>\n"
    ]
    |> IO.iodata_to_binary()
  end

  @doc "How many line keys a model has that Q-PBX manages (at most 16; 16 for a model it does not know)."
  @spec key_count(String.t() | nil) :: non_neg_integer()
  def key_count(model), do: Settings.key_count(model, @keys)

  defp account(s) do
    hostport = &"#{&1}:#{s.port}"

    [
      {"Line_Enable_1_", "Yes"},
      {"Display_Name_1_", s.name},
      {"User_ID_1_", s.username},
      {"Auth_ID_1_", s.username},
      {"Password_1_", s.password},
      {"Proxy_1_", hostport.(s.domain)},
      {"SIP_Transport_1_", "TLS"},
      {"Use_DNS_SRV_1_", "No"},
      {"Register_1_", "Yes"},
      {"Register_Expires_1_", s.register_seconds},
      {"Secure_Call_Option_1_", "Optional"},
      {"NAT_Keep_Alive_Enable_1_", "Yes"},
      {"NAT_Keep_Alive_Intvl", "20"},
      {"Voice_Mail_Number", s.voicemail},
      {"Voice_Mail_Enable_1_", "Yes"}
    ] ++
      case s.proxies do
        {first, second} ->
          [
            {"Outbound_Proxy_1_", hostport.(first)},
            {"Alternate_Outbound_Proxy_1_", hostport.(second)},
            {"Use_OB_Proxy_In_Dialog_1_", "Yes"}
          ]

        nil ->
          [{"Outbound_Proxy_1_", ""}, {"Alternate_Outbound_Proxy_1_", ""}]
      end
  end

  # Keys Q-PBX manages: every one the model has (a key cleared in the portal is cleared on the phone).
  defp keys(nil, _count), do: []

  defp keys(keys, count) do
    keys
    |> Enum.take(count)
    |> Enum.with_index(1)
    |> Enum.flat_map(fn {key, n} ->
      {ext, function, label} =
        case key do
          # `;` and `=` would end the label's field.
          {:blf, e, label} ->
            {"Disabled", "fnc=blf+sd;sub=#{e}@$PROXY;nme=#{String.replace(label, ~r/[;=]/, " ")}",
             label}

          :line ->
            {"1", "", ""}

          :none ->
            {"Disabled", "", ""}
        end

      [
        {"Extension_#{n}_", ext},
        {"Short_Name_#{n}_", label},
        {"Extended_Function_#{n}_", function}
      ]
    end)
  end

  defp directory(s),
    do: [
      {"XML_Directory_Service_Name", "Phonebook"},
      {"XML_Directory_Service_URL", s.phonebook_url <> "/cisco.xml"},
      {"XML_User_Name", s.fetch_user},
      {"XML_Password", s.fetch_password || ""}
    ]

  @doc false
  # The organization's time zone and summer time by its POSIX rule.
  def time(rule) do
    case PosixTz.parts(rule) do
      {minutes, summer} ->
        [{"Time_Zone", zone(minutes)}, {"Ignore_DHCP_Time_Offset", "Yes"}] ++ summer(summer)

      nil ->
        []
    end
  end

  defp zone(minutes) do
    sign = if minutes < 0, do: "-", else: "+"
    pad = &String.pad_leading(Integer.to_string(&1), 2, "0")
    "GMT#{sign}#{pad.(div(abs(minutes), 60))}:#{pad.(rem(abs(minutes), 60))}"
  end

  defp summer(nil), do: [{"Daylight_Saving_Time_Enable", "No"}]

  defp summer([start, stop]),
    do: [
      {"Daylight_Saving_Time_Enable", "Yes"},
      {"Daylight_Saving_Time_Rule", "start=#{rule(start)};end=#{rule(stop)};save=1"}
    ]

  # The weekday on or after the week's first day (day -1: the last); Cisco counts weekdays from
  # Monday (1) to Sunday (7), POSIX from Sunday (0).
  defp rule({month, week, day, hour}),
    do:
      "#{month}/#{if week == 5, do: -1, else: (week - 1) * 7 + 1}/#{if day == 0, do: 7, else: day}/#{hour}"

  defp fetching(s),
    do: [
      {"Provision_Enable", "Yes"},
      {"Resync_On_Reset", "Yes"},
      {"Resync_Periodic", "86400"},
      {"Resync_From_SIP", "Yes"},
      {"Profile_Rule", "[--uid #{s.fetch_user} --pwd #{s.fetch_password}]#{s.prov_url}/$MA.xml"}
    ]

  defp escape(v),
    do:
      v
      |> to_string()
      |> String.replace("&", "&amp;")
      |> String.replace("<", "&lt;")
      |> String.replace(">", "&gt;")
      |> String.replace("\n", " ")
end
