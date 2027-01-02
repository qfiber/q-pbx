defmodule QPBX.Edge do
  @moduledoc """
  Public API of the edge area: Kamailio integration. Kamailio keeps tenant domains,
  credential hashes, trunks (dispatcher) and allow lists in memory, loaded from read-only
  views in the `kamailio` schema; this area tells it to reload when something changes, and
  pushes registration trunks (with their passwords) over JSON-RPC. See `lib/qpbx/edge/README.md`.
  """
  use Boundary,
    deps: [QPBX.Repo, QPBX.Core, QPBX.Events, QPBX.Firewall, QPBX.Telephony],
    exports: [Reloader, Registrations, Bans, Settings, Ban, Presence, TrunkMonitor]

  import Ecto.Query
  alias QPBX.Core.Leader
  alias QPBX.Edge.{Ban, Settings}
  alias QPBX.Repo

  @htables ["credentials", "domains", "trunks", "settings"]

  @doc "Every edge's JSON-RPC URL (a cell has several, the first is the default one)."
  @spec urls() :: [String.t()]
  def urls, do: config()[:jsonrpc_urls] || List.wrap(config()[:jsonrpc_url])

  @doc "An edge's address as its URL names it (`\"127.0.0.1\"` on a single server)."
  @spec host(String.t()) :: String.t() | nil
  def host(url), do: URI.parse(url).host

  @doc "Calls a Kamailio JSON-RPC method on the default edge. `{:ok, result}` or `{:error, reason}`; `:ok`-like no-op when no Kamailio is configured."
  def rpc(method, params \\ []), do: rpc_at(config()[:jsonrpc_url], method, params)

  @doc """
  Calls a method on every edge (reloads: each keeps its own copy). `{:ok, nil}` when all
  answered, else the first error.
  """
  def rpc_all(method, params \\ []) do
    urls()
    |> Enum.map(&rpc_at(&1, method, params))
    |> Enum.find({:ok, nil}, &match?({:error, _}, &1))
  end

  @doc "Calls a method on the edge at `url`."
  def rpc_at(url, method, params \\ []) do
    case url do
      nil ->
        {:ok, nil}

      url ->
        body = %{jsonrpc: "2.0", method: method, params: params, id: 1}

        opts =
          [url: url, json: body, receive_timeout: 5_000, retry: false] ++
            (config()[:req_options] || [])

        case Req.post(opts) do
          {:ok, %{status: 200, body: %{"result" => result}}} -> {:ok, result}
          {:ok, %{status: 200, body: %{"error" => error}}} -> {:error, error}
          {:ok, %{status: status}} -> {:error, {:http, status}}
          {:error, e} -> {:error, e}
        end
    end
  end

  @doc ~s(Reloads one of Kamailio's in-memory tables: "credentials", "domains" or "trunks".)
  def reload(table) when table in @htables, do: ok(rpc_all("htable.reload", [table]))

  @doc "The protection settings, and how long phones may stay registered (Kamailio's own settings)."
  def reload_settings do
    s = get_settings()

    with :ok <- reload("settings"),
         :ok <- registrar("min_expires", s.registration_min_seconds),
         do: registrar("max_expires", s.registration_max_seconds)
  end

  defp registrar(name, value), do: ok(rpc_all("cfg.seti", ["registrar", name, value]))

  @doc "Reloads trunks: their htable and the dispatcher sets (addresses, failover, pings)."
  def reload_trunks do
    with :ok <- reload("trunks"), do: ok(rpc_all("dispatcher.reload"))
  end

  @doc "Reloads the allow lists (platform SIP allows and tenant office IPs)."
  def reload_allowlist, do: ok(rpc_all("permissions.addressReload"))

  @doc "The trunks' latest up/down view (`QPBX.Edge.TrunkMonitor`)."
  def trunk_status, do: Leader.run(QPBX.Edge.TrunkMonitor, :status, [])

  ## Registrations reported by Kamailio

  @doc "A device's registration change from Kamailio (see `QPBX.Edge.RegistrationEvents`)."
  # On the cell's leader, which keeps where each phone is and the calls waiting for one.
  def registration_report(params),
    do: Leader.run(QPBX.Edge.RegistrationEvents, :report, [params])

  @doc "The shared secret Kamailio sends with its reports (nil: reports are refused)."
  def event_secret, do: config()[:event_secret]

  ## Protection settings (platform admins)

  def get_settings, do: Repo.get!(Settings, true)
  def change_settings(%Settings{} = s, attrs \\ %{}), do: Settings.changeset(s, attrs)

  @doc "Saves the settings (audited); Kamailio applies them within seconds, no restart."
  def update_settings(attrs, actor) do
    cs = Settings.changeset(get_settings(), attrs)

    result =
      Repo.transaction(fn ->
        with {:ok, s} <- Repo.update(cs),
             {:ok, _} <- QPBX.Core.audit(actor, "edge_settings.update", nil, cs.changes) do
          s
        else
          {:error, e} -> Repo.rollback(e)
        end
      end)

    with {:ok, _} <- result do
      QPBX.Events.publish(%QPBX.Events.ConfigChanged{
        kind: "edge_settings",
        at: DateTime.utc_now()
      })

      result
    end
  end

  @doc """
  Tells call control where each registered device login is now (IPv6 or IPv4, TLS or not), from
  Kamailio's location table (`QPBX.Telephony.device_contact/3`): after the app starts, before
  the phones' next renewals report it. `:ok` or `{:error, reason}`.
  """
  def sync_device_families do
    urls()
    |> Enum.map(&sync_device_families_at/1)
    |> Enum.find(:ok, &(&1 != :ok))
  end

  defp sync_device_families_at(url) do
    case rpc_at(url, "ul.dump") do
      {:ok, %{"Domains" => domains}} ->
        for %{"Domain" => %{"AoRs" => aors}} <- domains,
            %{"Info" => %{"AoR" => aor, "Contacts" => [_ | _] = contacts}} <- aors,
            [login, domain] <- [String.split(aor, "@", parts: 2)],
            do: device_contact(login, domain, contacts, host(url))

        :ok

      {:ok, nil} ->
        :ok

      {:ok, _} ->
        {:error, :unexpected}

      error ->
        error
    end
  end

  # The socket it registered on ("tls:[2001:db8::1]:5061"): an IPv6 one is written in brackets
  # ("::" reads as IPv6, "0.0.0.0" as IPv4).
  defp device_contact(login, domain, contacts, edge) do
    socket = get_in(hd(contacts), ["Contact", "Socket"]) || ""
    [proto | _] = String.split(socket, ":", parts: 2)
    family = if String.contains?(socket, "["), do: "::", else: "0.0.0.0"
    QPBX.Telephony.device_contact(login, domain, family, proto, edge)
  end

  @doc "The server's service addresses (`QPBX_SERVICE_IPS`)."
  def service_ips, do: config()[:service_ips] || []

  @doc "The default edge's service IPv4 address (behind NAT the public one), or nil."
  def service_ipv4,
    do: config()[:edge_ipv4] || Enum.find(service_ips(), &(not String.contains?(&1, ":")))

  @doc "Behind NAT: the service addresses hold the public IPv4 address and the server's own."
  @spec behind_nat?() :: boolean()
  def behind_nat?, do: Enum.count(service_ips(), &(not String.contains?(&1, ":"))) > 1

  @doc "The server's service IPv6 address, or nil."
  def service_ipv6, do: Enum.find(service_ips(), &String.contains?(&1, ":"))

  ## Bans

  @doc "The IPv4 addresses that `name` leads to, sorted, and whether all of them are this server's or its portal's."
  @spec leads_here(String.t()) :: {boolean(), [String.t()]}
  def leads_here(name) do
    portal = URI.parse(Application.fetch_env!(:qpbx, :portal_url)).host
    found = addresses(name)
    {found != [] and found -- (addresses(portal) ++ service_ips()) == [], found}
  end

  defp addresses(name) do
    name
    |> String.to_charlist()
    |> :inet_res.lookup(:in, :a, timeout: 3_000)
    |> Enum.map(&QPBX.Core.IP.to_string/1)
    |> Enum.sort()
  end

  @doc """
  Tells a registered device to fetch its configuration again: a SIP NOTIFY `Event: check-sync`
  (Grandstream and most desk phones) to every address it registered from, sent by Kamailio
  (`tm.t_uac_wait`) over the phone's own connection. A phone that challenges it (401 or 407, as
  a Grandstream does by default) gets it again with the digest answer from `password`, the
  device's SIP password. `{:ok, [reply code]}`, or `{:error, :not_registered}`.
  """
  @spec check_sync(String.t(), String.t(), String.t() | nil) ::
          {:ok, [integer()]} | {:error, :not_registered}
  def check_sync(username, domain, password \\ nil) do
    # The edge that holds it (a cell's edges each hold their own phones).
    found =
      Enum.find_value(urls(), fn url ->
        case rpc_at(url, "ul.lookup", ["location", "#{username}@#{domain}"]) do
          {:ok, %{"Contacts" => [_ | _] = contacts}} -> {url, contacts}
          _ -> nil
        end
      end)

    case found do
      {url, contacts} ->
        {:ok,
         for(
           c <- contacts,
           do: check_sync_one(url, c["Contact"] || c, username, domain, password)
         )}

      nil ->
        {:error, :not_registered}
    end
  end

  defp check_sync_one(url, contact, username, domain, password) do
    # Behind NAT: to the address its REGISTER came from (Kamailio shows none as "[not set]").
    hop = if contact["Received"] in [nil, "", "[not set]"], do: ".", else: contact["Received"]
    uri = contact["Address"]
    call_id = "check-sync-#{System.unique_integer([:positive])}"

    headers =
      "From: <sip:provisioning@#{domain}>;tag=#{System.unique_integer([:positive])}\r\n" <>
        "To: <sip:#{username}@#{domain}>\r\nCall-ID: #{call_id}\r\nEvent: check-sync\r\n" <>
        "Subscription-State: terminated\r\n"

    send = fn cseq, extra ->
      rpc_at(url, "tm.t_uac_wait", [
        "NOTIFY",
        uri,
        hop,
        contact["Socket"],
        headers <> "CSeq: #{cseq} NOTIFY\r\n" <> extra,
        ""
      ])
    end

    # A phone that challenges it (Grandstream by default) gets the answer from its own login.
    first = send.(1, "")

    with {:ok, [code, _, reply | _]} when code in [401, 407] and is_binary(password) <- first,
         answer when is_binary(answer) <-
           QPBX.Edge.Digest.answer(code, reply, "NOTIFY", uri, username, password) do
      result_code(send.(2, answer))
    else
      _ -> result_code(first)
    end
  end

  defp result_code({:ok, [code | _]}) when is_integer(code), do: code
  defp result_code(_), do: 0

  @doc """
  The devices registered now, as `{sip_user, domain}`, from Kamailio's memory (an empty list
  when Kamailio does not answer). A dashboard count, not a record.
  """
  def registered_devices do
    urls() |> Enum.flat_map(&registered_devices_at/1) |> Enum.uniq()
  end

  defp registered_devices_at(url) do
    case rpc_at(url, "ul.dump", ["brief"]) do
      {:ok, %{"Domains" => domains}} ->
        # "brief" lists %{"AoR" => ...}; the full dump wraps it in "Info".
        for %{"Domain" => %{"AoRs" => aors}} <- domains,
            entry <- aors,
            aor = entry["AoR"] || get_in(entry, ["Info", "AoR"]),
            is_binary(aor),
            [user, domain] <- [String.split(aor, "@", parts: 2)],
            do: {user, domain}

      _ ->
        []
    end
  end

  @doc "Active bans, newest first."
  def list_bans do
    now = DateTime.utc_now()
    Repo.all(from b in Ban, where: b.expires_at > ^now, order_by: [desc: b.inserted_at])
  end

  @doc """
  Lifts a ban now: in Kamailio, in the database, and for a whole address its automatic
  firewall block. Audited.
  """
  def lift_ban(key, actor) when is_binary(key) do
    ban = Repo.get(Ban, key)
    _ = rpc_all("htable.delete", ["ipban", key])
    if ban, do: Repo.delete!(ban)
    if ban && is_nil(ban.port), do: QPBX.Firewall.unban(ban.ip, actor)
    QPBX.Core.audit(actor, "edge_ban.lift", nil, %{key: key})
    :ok
  end

  def config, do: Application.get_env(:qpbx, __MODULE__, [])

  defp ok({:ok, _}), do: :ok
  defp ok(error), do: error
end
