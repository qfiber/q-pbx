defmodule QPBX.Core.Provisioned do
  @moduledoc """
  Devices that fetch their configuration (a MAC set; `QPBX.Provisioning` serves it). Such a
  device keeps its SIP password encrypted, since its config must carry it; others stay HA1-only.
  A device that gets a MAC gets its own fetch password (`prov_secret`) and a window of
  #{7} days in which it may fetch without one: a factory-reset phone knows no password yet.
  The first config sets the fetch password on the phone; its first fetch with it closes the
  window (`confirmed/1`), and from then on a guessed MAC gets nothing.
  """
  import Ecto.Query
  alias QPBX.Core.{Device, Extension, SipCredential, Tenant}
  alias QPBX.Repo

  @window_days 7

  @doc false
  # Inside the caller's transaction: a device with a MAC keeps `password` and opens its window.
  def enable(%Device{mac: mac} = device, %SipCredential{} = cred, password) when is_binary(mac) do
    Repo.update!(Ecto.Changeset.change(cred, password: password))

    Repo.update!(
      Ecto.Changeset.change(device,
        prov_secret: Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false),
        prov_until: DateTime.add(DateTime.utc_now(:second), @window_days * 86_400)
      )
    )
  end

  def enable(device, _cred, _password), do: device

  @doc false
  # A new SIP password for a device: a provisioned one keeps it for its next config. Its fetch
  # password stays; a phone that never fetched with it (its window was never closed) gets a new
  # #{7}-day window, so a missed first fetch can be retried.
  def keep_password(%Device{mac: mac} = device, %SipCredential{} = cred, password)
      when is_binary(mac) do
    Repo.update!(Ecto.Changeset.change(cred, password: password))

    if device.prov_until,
      do:
        Repo.update!(
          Ecto.Changeset.change(device,
            prov_until: DateTime.add(DateTime.utc_now(:second), @window_days * 86_400)
          )
        ),
      else: device
  end

  def keep_password(device, _cred, _password), do: device

  @doc """
  The device that fetches as `mac` (12 lowercase hex digits), with what its config needs:
  `%{device, extension, tenant, username, password, voicemail_code}`; nil when no device has
  that MAC.
  """
  @spec for_mac(String.t()) :: map() | nil
  def for_mac(mac) when is_binary(mac) do
    with %{tenant: t} = d <- device_by_mac(mac),
         do: Map.put(d, :voicemail_code, QPBX.Core.FeatureCodes.codes_of(t.id)["voicemail"])
  end

  defp device_by_mac(mac) do
    Repo.one(
      from d in Device,
        join: c in SipCredential,
        on: c.id == d.sip_credential_id,
        join: e in Extension,
        on: e.id == d.extension_id,
        join: t in Tenant,
        on: t.id == d.tenant_id,
        where: d.mac == ^mac and c.enabled,
        select: %{
          device: d,
          extension: e,
          tenant: t,
          username: c.username,
          password: c.password
        }
    )
  end

  @doc "The device fetched with its own password: the first-fetch window is closed."
  def confirmed(%Device{prov_until: nil}), do: :ok

  def confirmed(%Device{} = device) do
    Repo.update!(Ecto.Changeset.change(device, prov_until: nil))
    :ok
  end

  @doc "Whether the device may still fetch without its password."
  def first_fetch_open?(%Device{prov_until: nil}), do: false

  def first_fetch_open?(%Device{prov_until: until}),
    do: DateTime.after?(until, DateTime.utc_now())
end
