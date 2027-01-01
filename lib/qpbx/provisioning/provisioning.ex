defmodule QPBX.Provisioning do
  @moduledoc """
  Public API of the provisioning area: phones fetch their configuration over HTTPS
  (`<portal>/prov/cfg<mac>.xml`), built from the database on each request (no files). Only a
  MAC registered on a device gets one. A new MAC may fetch without a password for 7 days
  (`QPBX.Core.Provisioned`); the config sets the phone's own fetch password and its first fetch
  with it closes that window. Every fetch is logged (`provisioning_logs`), known MAC or not.
  See `lib/qpbx/provisioning/README.md`.
  """
  use Boundary, deps: [QPBX.Core, QPBX.Edge, QPBX.Repo], exports: []

  import Ecto.Query
  alias QPBX.Core
  alias QPBX.Core.Scope

  alias QPBX.Provisioning.{
    Alcatel,
    Cisco,
    Fanvil,
    Grandstream,
    Log,
    Phonebook,
    Poly,
    Snom,
    Unify,
    Yealink
  }

  alias QPBX.Repo

  # Each brand of phone (`QPBX.Provisioning.Brand`). For a file name several brands ask for, the
  # one whose User-Agent matches, else the one without a User-Agent rule.
  @brands %{
    grandstream: Grandstream,
    alcatel: Alcatel,
    yealink: Yealink,
    fanvil: Fanvil,
    poly: Poly,
    cisco: Cisco,
    snom: Snom
  }

  @type brand :: :grandstream | :alcatel | :yealink | :fanvil | :poly | :cisco | :snom

  @typedoc """
  A fetch: the MAC asked for, the brand whose file it is (`file/2`; Grandstream when left out)
  and the file's name, the password sent (nil: none), and where it came from.
  """
  @type request :: %{
          optional(:format) => brand(),
          optional(:file) => String.t(),
          mac: String.t(),
          password: String.t() | nil,
          ip: String.t() | nil,
          user_agent: String.t() | nil,
          base_url: String.t()
        }

  @doc """
  The configuration for a fetch: `{:ok, file}`, or `{:error, :unauthorized}` (no or a wrong fetch
  password once the first-fetch window is closed, and also no such MAC or a device whose SIP
  password was never kept: a guessed MAC learns nothing from the answer); `{:error, :not_found}`
  for Poly's shared directory, which names no phone.
  """
  @spec fetch(request()) :: {:ok, String.t()} | {:error, :not_found | :unauthorized}
  def fetch(%{mac: mac} = req) do
    d = Core.provisioning_device(mac)
    {result, outcome} = decide(d, req)
    log(d, req, outcome)
    result
  end

  # Poly's shared directory file names no phone: a fixed name, not a guess.
  defp decide(nil, %{mac: "000000000000"}), do: {{:error, :not_found}, "unknown_mac"}
  defp decide(nil, _req), do: {{:error, :unauthorized}, "unknown_mac"}
  defp decide(%{password: nil}, _req), do: {{:error, :unauthorized}, "no_password"}

  defp decide(d, req) do
    cond do
      is_binary(req.password) and
          Plug.Crypto.secure_compare(req.password, d.device.prov_secret || "") ->
        :ok = Core.provisioning_confirmed(d.device)
        {{:ok, render(d, req)}, "ok"}

      is_nil(req.password) and Core.provisioning_first_fetch?(d.device) ->
        :ok = Core.provisioning_fetched_open(d.device)
        {{:ok, render(d, req)}, "first_fetch"}

      is_nil(req.password) ->
        {{:error, :unauthorized}, "password_needed"}

      true ->
        {{:error, :unauthorized}, "wrong_password"}
    end
  end

  defp render(d, req),
    do:
      @brands[Map.get(req, :format, :grandstream)].config(
        d,
        req.base_url,
        Map.get(req, :file, "")
      )

  @doc """
  The brand and MAC of a file a phone asks for (`cfg000b82123456.xml`), told apart by the phone's
  User-Agent when several brands ask for the same name; `:error` for any other name.
  """
  @spec file(String.t(), String.t() | nil) :: {:ok, brand(), String.t()} | :error
  def file(name, user_agent) do
    found =
      for {brand, mod} <- @brands,
          re <- mod.files(),
          [_, mac] <- [Regex.run(re, name)],
          do: {brand, mod, mac}

    # The brand whose User-Agent matches, else the one without a rule, else the only one asking.
    pick =
      Enum.find(found, fn {_, mod, _} ->
        mod.user_agent() && is_binary(user_agent) && user_agent =~ mod.user_agent()
      end) ||
        Enum.find(found, fn {_, mod, _} -> is_nil(mod.user_agent()) end) ||
        if(match?([_], found), do: hd(found))

    case pick do
      {brand, _, mac} -> {:ok, brand, mac}
      nil -> :error
    end
  end

  @doc """
  A Unify phone's WPI message (`QPBX.Provisioning.Unify`): `{:ok, message, mac}` (the MAC its
  items name, or nil) or `:error`; at most `workpoint_max_bytes/0`.
  """
  @spec workpoint_message(String.t()) :: {:ok, Unify.message(), String.t() | nil} | :error
  def workpoint_message(body) do
    with {:ok, msg} <- Unify.parse(body), do: {:ok, msg, Unify.mac(msg)}
  end

  @doc "The largest WPI message read."
  @spec workpoint_max_bytes() :: pos_integer()
  def workpoint_max_bytes, do: Unify.max_bytes()

  @doc """
  The answer to a Unify phone's message: all its items asked for, its settings once it sent them
  (logged as a fetch; its SIP password only in the device's first-fetch window, which this
  closes), else the end of the exchange.
  """
  @spec workpoint(Unify.message(), String.t() | nil, String.t()) :: String.t()
  def workpoint(%{nonce: nonce} = msg, ip, base_url) do
    case msg do
      %{reason: "reply-to", action: "ReadAllItems", status: "accepted"} ->
        case unify_settings(msg, ip, base_url) do
          [] -> Unify.answer(nonce, "CleanUp")
          items -> Unify.answer(nonce, "WriteItems", items)
        end

      %{reason: r} when r in ["reply-to", "local-changes"] ->
        Unify.answer(nonce, "CleanUp")

      _ ->
        Unify.answer(nonce, "ReadAllItems")
    end
  end

  defp unify_settings(%{items: items} = msg, ip, base_url) do
    mac = Unify.mac(msg)
    type = items["device-type"]

    req = %{
      mac: mac || "",
      ip: ip,
      user_agent: Enum.join(Enum.reject([type, items["software-version"]], &is_nil/1), " ")
    }

    d = mac && Core.provisioning_device(mac)

    cond do
      is_nil(mac) ->
        []

      is_nil(d) ->
        log(nil, req, "unknown_mac")
        []

      is_nil(d.password) ->
        log(d, req, "no_password")
        []

      not unify?(d.device) ->
        log(d, req, "not_unify")
        []

      Core.provisioning_first_fetch?(d.device) ->
        # The phone sends nothing of its own later: the password goes out once.
        :ok = Core.provisioning_confirmed(d.device, type)
        log(d, req, "first_fetch")
        Unify.settings(d, base_url, type, true)

      true ->
        log(d, req, "ok")
        Unify.settings(d, base_url, type, false)
    end
  end

  # WorkPoint has no password of its own: it answers Unify devices only, never another brand's
  # MAC (whose account details it would give anyone); a device without a model in its window.
  defp unify?(device),
    do:
      Unify.model?(device.model) or
        (is_nil(device.model) and Core.provisioning_first_fetch?(device))

  @doc "The content type of a brand's files."
  @spec content_type(brand()) :: String.t()
  def content_type(brand), do: @brands[brand].content_type()

  defp log(d, req, outcome) do
    Repo.insert!(%Log{
      tenant_id: d && d.tenant.id,
      device_id: d && d.device.id,
      mac: req.mac,
      ip: req.ip,
      user_agent: req.user_agent && String.slice(req.user_agent, 0, 255),
      result: outcome
    })
  end

  # The phonebook's file names, each a format of `QPBX.Provisioning.Phonebook`.
  @phonebooks %{
    "phonebook.xml" => :grandstream,
    "yealink.xml" => :yealink,
    "cisco.xml" => :cisco,
    "snom.xml" => :snom
  }

  @doc """
  The company phonebook for a provisioned device (#50, `QPBX.Provisioning.Phonebook`), in the
  format `file` names (`phonebook.xml` Grandstream's, `yealink.xml` Yealink's, `cisco.xml`
  Cisco's, `snom.xml` Snom's): only with its own
  fetch password, which its configuration set (no first-fetch window); `{:ok, xml}`,
  `{:error, :not_found}` (any other file name) or `{:error, :unauthorized}` (also no such MAC).
  Not logged: phones fetch it on a timer.
  """
  @spec phonebook(%{mac: String.t(), file: String.t(), password: String.t() | nil}) ::
          {:ok, String.t()} | {:error, :not_found | :unauthorized}
  def phonebook(%{mac: mac, file: file, password: password}) do
    with {:ok, format} <- Map.fetch(@phonebooks, file),
         %{password: pw, device: device, tenant: t} when is_binary(pw) <-
           Core.provisioning_device(mac),
         true <-
           is_binary(password) and
             Plug.Crypto.secure_compare(password, device.prov_secret || "") do
      {:ok, Phonebook.of_tenant(format, t)}
    else
      :error -> {:error, :not_found}
      _ -> {:error, :unauthorized}
    end
  end

  @doc """
  Tells one of the organization's provisioned devices to fetch its settings now (SIP NOTIFY
  check-sync through `QPBX.Edge`): `:ok`, `{:error, :no_mac}` (not a provisioned device),
  `{:error, :not_registered}`, `{:error, {:refused, codes}}` (the phone's SIP answers) or
  `{:error, :not_found}` (not one of the organization's devices).
  """
  @spec provision_now(Scope.t(), String.t()) ::
          :ok | {:error, :no_mac | :not_registered | :not_found | {:refused, [integer()]}}
  def provision_now(%Scope{kind: :tenant, tenant_id: tid} = scope, device_id) do
    with %{} = device <- Core.get_device(scope, device_id) || {:error, :not_found},
         true <- is_binary(device.mac) || {:error, :no_mac},
         {:ok, codes} <-
           QPBX.Edge.check_sync(
             device.sip_credential.username,
             Core.get_tenant(tid).sip_domain,
             device.sip_credential.password
           ) do
      if Enum.any?(codes, &(&1 in 200..299)), do: :ok, else: {:error, {:refused, codes}}
    end
  end

  @doc "Tells all of a company's phones that are registered here to fetch their settings now: it went to another cell."
  @spec provision_all(String.t()) :: :ok
  def provision_all(tenant_id) do
    scope = %Scope{kind: :tenant, tenant_id: tenant_id}

    ids =
      Scope.run(scope, fn ->
        Repo.all(
          from d in Core.Device,
            where: d.tenant_id == ^tenant_id and not is_nil(d.mac),
            distinct: d.mac,
            order_by: [d.mac, d.port],
            select: d.id
        )
      end)

    # One that does not answer takes Kamailio half a minute.
    ids
    |> Task.async_stream(&provision_now(scope, &1),
      max_concurrency: 20,
      timeout: 40_000,
      on_timeout: :kill_task
    )
    |> Stream.run()
  end

  @doc """
  A cell's SIP proxy name (`sip.<base domain>`, its SRV records list every edge), what a phone set
  up by hand takes as outbound proxy; nil on a single server.
  """
  @spec sip_proxy() :: String.t() | nil
  def sip_proxy, do: Application.get_env(:qpbx, __MODULE__, [])[:sip_proxy]

  @doc "The latest fetch of each of these devices, `%{device_id => Log}` (the organization's own)."
  @spec last_fetches(Scope.t(), [String.t()]) :: %{String.t() => Log.t()}
  def last_fetches(%Scope{kind: :tenant, tenant_id: tid} = scope, device_ids) do
    Scope.run(scope, fn ->
      Repo.all(
        from l in Log,
          where: l.tenant_id == ^tid and l.device_id in ^device_ids,
          distinct: l.device_id,
          order_by: [asc: l.device_id, desc: l.inserted_at]
      )
    end)
    |> Map.new(&{&1.device_id, &1})
  end

  @doc "A device's latest fetches, newest first (the organization's own devices only)."
  @spec fetches(Scope.t(), String.t(), pos_integer()) :: [Log.t()]
  def fetches(%Scope{kind: :tenant, tenant_id: tid} = scope, device_id, limit \\ 20) do
    Scope.run(scope, fn ->
      Repo.all(
        from l in Log,
          where: l.tenant_id == ^tid and l.device_id == ^device_id,
          order_by: [desc: l.inserted_at],
          limit: ^limit
      )
    end)
  end
end
