defmodule QPBX.Core.Provisioned do
  @moduledoc """
  Devices that fetch their configuration (a MAC set; `QPBX.Provisioning` serves it). Such a
  device keeps its SIP password encrypted, since its config must carry it; others stay HA1-only.
  A device that gets a MAC gets its own fetch password (`prov_secret`) and a window of
  #{7} days in which it may fetch without one: a factory-reset phone knows no password yet.
  The first config sets the fetch password on the phone; its first fetch with it closes the
  window (`confirmed/1`), and from then on a guessed MAC gets nothing. A fetch without it
  shortens the window to #{10} minutes (`fetched_open/1`): enough for the rest of the phone's
  files at that start, never days for whoever guessed the MAC.
  """
  import Ecto.Query
  alias QPBX.Core.{Device, Extension, SipCredential, Tenant}
  alias QPBX.Repo

  @window_days 7
  @after_first_fetch 10 * 60

  @doc false
  # Inside the caller's transaction (the organization's scope): a MAC is shared only by the ports
  # of one adapter, or the handsets of one DECT base (desk phones each with a handset number);
  # the database keeps the ports apart and the MAC in one organization.
  def shared_mac(cs) do
    mac = Ecto.Changeset.get_field(cs, :mac)
    kind = Ecto.Changeset.get_field(cs, :kind)
    handset? = kind == "desk_phone" and not is_nil(Ecto.Changeset.get_field(cs, :port))

    if mac &&
         Repo.exists?(
           from d in Device,
             where:
               d.mac == ^mac and
                 not ((d.kind == "ata" and ^kind == "ata") or
                        (d.kind == "desk_phone" and not is_nil(d.port) and ^handset?))
         ),
       do: Ecto.Changeset.add_error(cs, :mac, "has already been taken"),
       else: cs
  end

  @doc false
  # Inside the caller's transaction: a device with a MAC keeps `password` and opens its window.
  # An adapter's port (a DECT base's handset) takes the fetch password the others have: one config
  # file serves them all.
  def enable(%Device{mac: mac} = device, %SipCredential{} = cred, password) when is_binary(mac) do
    Repo.update!(Ecto.Changeset.change(cred, password: password))

    secret =
      Repo.one(
        from d in Device,
          where: d.mac == ^mac and d.id != ^device.id and not is_nil(d.prov_secret),
          select: d.prov_secret,
          limit: 1
      ) || Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)

    Repo.update!(
      Ecto.Changeset.change(device,
        prov_secret: secret,
        prov_until: DateTime.add(DateTime.utc_now(:second), @window_days * 86_400)
      )
    )
  end

  def enable(device, _cred, _password), do: device

  @doc false
  # A new SIP password for a device: a provisioned one keeps it for its next config. Its fetch
  # password stays, and a new #{7}-day window opens: a factory-reset phone has lost its fetch
  # password, and a working one closes the window at its next fetch (it sends the password).
  def keep_password(%Device{mac: mac} = device, %SipCredential{} = cred, password)
      when is_binary(mac) do
    Repo.update!(Ecto.Changeset.change(cred, password: password))

    Repo.update!(
      Ecto.Changeset.change(device,
        prov_until: DateTime.add(DateTime.utc_now(:second), @window_days * 86_400)
      )
    )
  end

  def keep_password(device, _cred, _password), do: device

  @doc """
  The device that fetches as `mac` (12 lowercase hex digits), with what its config needs:
  `%{device, extension, tenant, username, password, voicemail_code, pickup_code, ports}`; nil when no device
  has that MAC. An adapter's ports are `ports` (each the same map, by port number), and the map
  itself is its lowest port's (a DECT base's handsets the same); a phone's `ports` is itself alone.
  """
  @spec for_mac(String.t()) :: map() | nil
  def for_mac(mac) when is_binary(mac) do
    case devices_by_mac(mac) do
      [] ->
        nil

      [%{tenant: t} | _] = ports ->
        codes = QPBX.Core.FeatureCodes.codes_of(t.id)

        ports =
          Enum.map(
            ports,
            &Map.merge(&1, %{voicemail_code: codes["voicemail"], pickup_code: codes["pickup"]})
          )

        Map.put(hd(ports), :ports, ports)
    end
  end

  defp devices_by_mac(mac) do
    Repo.all(
      from d in Device,
        join: c in SipCredential,
        on: c.id == d.sip_credential_id,
        join: e in Extension,
        on: e.id == d.extension_id,
        join: t in Tenant,
        on: t.id == d.tenant_id,
        where: d.mac == ^mac and c.enabled,
        order_by: d.port,
        select: %{
          device: d,
          extension: e,
          tenant: t,
          username: c.username,
          password: c.password
        }
    )
  end

  @doc "The device fetched with its own password: the window closes (for every port of an adapter)."
  def confirmed(%Device{mac: mac}) do
    Repo.update_all(from(d in Device, where: d.mac == ^mac and not is_nil(d.prov_until)),
      set: [prov_until: nil]
    )

    :ok
  end

  @doc "A fetch without the password: the window ends #{10} minutes from now at the latest."
  def fetched_open(%Device{mac: mac}) do
    soon = DateTime.add(DateTime.utc_now(:second), @after_first_fetch)

    Repo.update_all(from(d in Device, where: d.mac == ^mac and d.prov_until > ^soon),
      set: [prov_until: soon]
    )

    :ok
  end

  @doc """
  A Unify phone's first exchange: the window closes, and a device without a model takes the one
  the phone named (WorkPoint answers only devices of a Unify model from then on).
  """
  def confirmed(%Device{mac: mac} = device, model) do
    :ok = confirmed(device)

    if is_binary(model) and model != "",
      do:
        Repo.update_all(from(d in Device, where: d.mac == ^mac and is_nil(d.model)),
          set: [model: String.slice(model, 0, 80)]
        )

    :ok
  end

  @doc "Whether the device (any port of an adapter) may still fetch without its password."
  def first_fetch_open?(%Device{mac: mac}) do
    now = DateTime.utc_now()
    Repo.exists?(from d in Device, where: d.mac == ^mac and d.prov_until > ^now)
  end
end
