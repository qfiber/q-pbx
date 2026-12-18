defmodule QPBX.Provisioning.Snom do
  @moduledoc """
  A Snom D series desk phone or M series DECT base (#86). Pointed at `https://<portal>/prov/`
  (by hand, DHCP option 66 or Snom's SRAPS), the phone asks for `snom<model>.htm` (not served),
  then `snom<model>-<MAC>.htm`; a base also `<MAC>.xml`. Both get the same file, which points the
  phone's `setting_server` at `https://<portal>/prov/{mac}.xml` (the phone fills in its MAC).

  Snom's XML settings (`<settings><phone-settings>`, an element per setting, `idx` an identity's
  number, `perm="R"` keeping the phone's user from changing it; `<functionKeys>` with `fkey`
  from index 0). Names from Snom's settings wiki (service.snom.com), its M900/M700/M300
  provisioning guide and the Snom templates of Wazo, NethVoice (Tancredi) and FusionPBX; not
  checked on a phone:

    * a desk phone's identity 1: `user_name`, `user_pname`, `user_pass`, `user_host` the
      organization's domain, `user_outbound` `<host>:5061;transport=tls` (a cell's two edges as a
      failover list), `user_expiry` 120, SRTP offered (`user_srtp` on, `user_savp` optional),
      `keepalive_interval` 20, `user_mailbox` the voicemail code
    * keys: `line`, `blf <ext>|<pickup code>` with its label, `none`; as many as the model has
      (`key_count/1`)
    * the company phonebook as remote directory 1 (`extdir_url`, `extdir_user`,
      `extdir_password`, hourly; firmware 10.1.178 or later), in Snom's `<tbook>` 2.0
    * time: `timezone`, a code from Snom's list (`priv/provisioning/snom_timezones.txt`)
    * fetching: `setting_server`, `http_client_user` and `http_client_pass` the phone's own,
      daily (`prov_polling_*`), settings only (`update_policy`); a check-sync fetches at once
    * a DECT base: server 1 (`user_host`, `user_outbound`, `srv_sip_transport` tls,
      `user_srtp` and `srv_srtp_auth` on), then extension N for handset N (`user_name`,
      `user_pname`, `user_pass`, `user_realname`, `user_mailnumber`, `subscr_sip_hs_idx` N,
      `subscr_sip_ua_data_server_id` 1); an extension without a handset is switched off

  shortcut: a DECT base gets no phonebook and only a cell's first edge (its settings for both
  are not known); its handsets pair by hand. shortcut: not known whether the phones trust the
  portal's certificate authority (Let's Encrypt), or which HTTP login a desk phone sends when
  fetching its settings: check on the first phone.
  """
  @behaviour QPBX.Provisioning.Brand
  alias QPBX.Provisioning.Settings

  # Function keys a model has (Snom's "Function Key Index Ranges", Tancredi where it is silent).
  @keys [
    {~w(D120 D140 D150), 2},
    {~w(D717), 3},
    {~w(D713), 4},
    {~w(D315 D712), 5},
    {~w(D375), 12}
  ]

  # shortcut: the handsets Q-PBX numbers (see `QPBX.Core.Device`); an M900 takes many more.
  @handsets 1..10

  @external_resource zones = Path.expand("../../../priv/provisioning/snom_timezones.txt", __DIR__)
  @zones (for line <- File.read!(zones) |> String.split("\n", trim: true),
              not String.starts_with?(line, "#"),
              into: %{} do
            [zone, code] = String.split(line, " ")
            {zone, code}
          end)

  @impl true
  def files, do: [~r/\Asnom[A-Za-z0-9]+-([0-9a-fA-F]{12})\.htm\z/, ~r/\A([0-9a-fA-F]{12})\.xml\z/]

  # "Mozilla/4.0 (compatible; snomD785-SIP 10.1.33.33 …)", "… (compatible; Snom M300 4.50 …)".
  @impl true
  def user_agent, do: ~r/snom/i

  @impl true
  def content_type, do: "text/xml"

  @impl true
  def config(d, base_url, _file) do
    s = Settings.build(d, base_url)
    by_port = Map.new(d.ports, fn p -> {p.device.port, p} end)

    {settings, keys} =
      if is_nil(d.device.port),
        do: {identity(s) ++ directory(s), keys(s, key_count(d.device.model))},
        else: {base(s) ++ Enum.flat_map(@handsets, &handset(&1, by_port, base_url)), []}

    [
      ~s(<?xml version="1.0" encoding="UTF-8"?>\n<settings>\n<phone-settings e="2">\n),
      for(
        {k, idx, v} <- settings ++ time(d.tenant.timezone) ++ fetching(s),
        do: element(k, idx, v)
      ),
      "</phone-settings>\n",
      if(keys == [], do: [], else: [~s(<functionKeys e="2">\n), keys, "</functionKeys>\n"]),
      "</settings>\n"
    ]
    |> IO.iodata_to_binary()
  end

  @doc "How many function keys of a model Q-PBX manages (at most 16; 16 for a model it does not know)."
  @spec key_count(String.t() | nil) :: non_neg_integer()
  def key_count(model), do: Settings.key_count(model, @keys)

  @doc "Snom's time zone code for a tz database zone; nil when Snom has none."
  @spec timezone(String.t() | nil) :: String.t() | nil
  def timezone(zone), do: @zones[zone]

  defp element(k, nil, v), do: ["<", k, ~s( perm="R">), escape(v), "</", k, ">\n"]

  defp element(k, idx, v),
    do: ["<", k, ~s( idx="), to_string(idx), ~s(" perm="R">), escape(v), "</", k, ">\n"]

  defp outbound(%{proxies: {first, second}, port: port}),
    do: "#{first}:#{port};transport=tls,#{second}:#{port};transport=tls"

  defp outbound(s), do: "#{s.domain}:#{s.port};transport=tls"

  defp identity(s),
    do: [
      {"user_active", 1, "on"},
      {"user_realname", 1, s.name},
      {"user_name", 1, s.username},
      {"user_pname", 1, s.username},
      {"user_pass", 1, s.password},
      {"user_host", 1, s.domain},
      {"user_outbound", 1, outbound(s)},
      {"user_expiry", 1, s.register_seconds},
      {"user_srtp", 1, "on"},
      {"user_savp", 1, "optional"},
      {"keepalive_interval", 1, "20"},
      {"user_mailbox", 1, s.voicemail}
    ]

  # Every key the model has (a key cleared in the portal is cleared on the phone).
  defp keys(%{keys: nil}, _count), do: []

  defp keys(s, count) do
    s.keys
    |> Enum.take(count)
    |> Enum.with_index()
    |> Enum.map(fn {key, i} ->
      {label, value} =
        case key do
          {:blf, e, label} -> {label, "blf #{e}|#{s.pickup}"}
          :line -> {"", "line"}
          :none -> {"", "none"}
        end

      [
        ~s(<fkey idx="#{i}" context="active" label="),
        escape(label),
        ~s(" perm="R">),
        escape(value),
        "</fkey>\n"
      ]
    end)
  end

  defp directory(s),
    do: [
      {"extdir_url", 1, s.phonebook_url <> "/snom.xml"},
      {"extdir_user", 1, s.fetch_user},
      {"extdir_password", 1, s.fetch_password || ""},
      {"extdir_interval", 1, "3600"}
    ]

  defp base(s) do
    host = with {first, _} <- s.proxies, do: first

    [
      {"user_host", 1, s.domain},
      {"user_outbound", 1, "#{host || s.domain}:#{s.port}"},
      {"srv_sip_transport", 1, "tls"},
      {"user_expiry", 1, s.register_seconds},
      {"user_srtp", 1, "on"},
      {"srv_srtp_auth", 1, "on"},
      {"keepalive_interval", 1, "on"}
    ]
  end

  defp handset(n, by_port, base_url) do
    case by_port[n] do
      nil ->
        [{"user_active", n, "off"}]

      p ->
        s = Settings.build(p, base_url)

        [
          {"user_active", n, "on"},
          {"user_realname", n, s.name},
          {"user_name", n, s.username},
          {"user_pname", n, s.username},
          {"user_pass", n, s.password},
          {"user_mailbox", n, "Voicemail"},
          {"user_mailnumber", n, s.voicemail},
          {"subscr_sip_line_name", n, s.name},
          {"subscr_sip_hs_idx", n, n},
          {"subscr_sip_ua_data_server_id", n, 1}
        ]
    end
  end

  defp time(zone) do
    case timezone(zone) do
      nil -> []
      code -> [{"timezone", nil, code}]
    end
  end

  defp fetching(s),
    do: [
      {"setting_server", nil, s.prov_url <> "/{mac}.xml"},
      {"http_client_user", nil, s.fetch_user},
      # A desk phone's name for it, then a DECT base's; each ignores the other's.
      {"http_client_pass", nil, s.fetch_password || ""},
      {"http_client_password", nil, s.fetch_password || ""},
      {"update_policy", nil, "settings_only"},
      {"prov_polling_enabled", nil, "on"},
      {"prov_polling_mode", nil, "rel"},
      {"prov_polling_period", nil, "86400"}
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
