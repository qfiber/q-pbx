defmodule QPBX.Core.Extensions do
  @moduledoc """
  Extensions and their devices, in a tenant scope. Creating an extension checks the plan's
  `max_extensions` under a lock on the tenant row, so parallel requests cannot pass it. A
  device gets its own SIP login `<extension>-<label>` (or the extension number when the label
  is empty) whose password is returned once.
  """
  import Ecto.Query

  alias QPBX.Core.{
    Audit,
    Changes,
    Device,
    Dialable,
    Extension,
    FaxBox,
    Locations,
    Owned,
    Provisioned,
    Resellers,
    Reservations,
    Scope,
    SipCredential,
    SipCredentials,
    Tenant
  }

  # Kinds a device may move between (`set_device_kind/4`).
  @app_kinds ~w(desk_phone softphone mobile)

  alias QPBX.Repo

  @doc "How many extensions each company has: `%{tenant_id => count}` (platform jobs)."
  def counts,
    do:
      Map.new(
        Repo.all(from e in Extension, group_by: e.tenant_id, select: {e.tenant_id, count()})
      )

  def list(%Scope{kind: :tenant, tenant_id: tid} = scope) do
    Scope.run(scope, fn ->
      Repo.all(
        from e in Extension,
          where: e.tenant_id == ^tid,
          order_by: e.number,
          preload: [devices: :sip_credential]
      )
    end)
  end

  @doc "The tenant's extensions among `ids`: id => `{number, name}`."
  def names(%Scope{kind: :tenant, tenant_id: tid} = scope, ids) do
    Scope.run(scope, fn ->
      Repo.all(
        from e in Extension,
          where: e.tenant_id == ^tid and e.id in ^ids,
          select: {e.id, {e.number, e.name}}
      )
    end)
    |> Map.new()
  end

  def get!(%Scope{kind: :tenant, tenant_id: tid} = scope, id) do
    Scope.run(scope, fn ->
      Repo.one!(
        from e in Extension,
          where: e.id == ^id and e.tenant_id == ^tid,
          preload: [devices: :sip_credential]
      )
    end)
  end

  def change(%Extension{} = ext \\ %Extension{}, attrs \\ %{}),
    do: Extension.changeset(ext, attrs)

  def create(%Scope{kind: :tenant, tenant_id: tid} = scope, attrs, actor) do
    tid
    |> Resellers.with_extension_room(&insert(scope, attrs, actor, &1))
    |> changed(tid, "extensions")
  end

  defp insert(%Scope{tenant_id: tid} = scope, attrs, actor, room?) do
    Scope.run(scope, fn ->
      tenant = Repo.one!(from t in Tenant, where: t.id == ^tid, lock: "FOR UPDATE")

      cs =
        %Extension{tenant_id: tid}
        |> Extension.changeset(attrs)
        |> Dialable.free(tid, :number, :extension)
        |> Owned.validate(:fax_box_id, FaxBox, tid, "is not one of this organization's fax boxes")
        |> Locations.validate(tid)

      with :ok <- within_reseller_limit(room?, cs),
           :ok <- within_limit(tenant, cs) do
        Changes.insert(cs, actor, "extension.create")
      end
    end)
  end

  def update(
        %Scope{kind: :tenant, tenant_id: tid} = scope,
        %Extension{tenant_id: tid} = ext,
        attrs,
        actor
      ) do
    Scope.run(scope, fn ->
      ext
      |> Extension.changeset(attrs)
      |> Dialable.free(tid, :number, :extension)
      |> Owned.validate(:fax_box_id, FaxBox, tid, "is not one of this organization's fax boxes")
      |> Locations.validate(tid)
      |> Changes.update(actor, "extension.update")
    end)
    |> changed(tid, "extensions")
    |> tap(fn
      {:ok, %{location_id: id} = e} when id != ext.location_id -> Locations.extension_moved(e)
      _ -> nil
    end)
  end

  @doc "Deletes the extension, its devices and their SIP logins."
  def delete(
        %Scope{kind: :tenant, tenant_id: tid} = scope,
        %Extension{tenant_id: tid} = ext,
        actor
      ) do
    devices = fn -> Repo.all(from d in Device, where: d.extension_id == ^ext.id) end

    delete = fn ->
      ext = Repo.preload(ext, [devices: :sip_credential], force: true)
      Repo.delete!(ext)
      for d <- ext.devices, do: SipCredentials.remove(d.sip_credential, actor)
      Repo.insert!(Audit.entry(actor, "extension.delete", ext, %{number: ext.number}))
      {:ok, ext}
    end

    {:ok, _} =
      Reservations.delete(devices, fn -> Scope.run(scope, delete) end)
      |> changed(tid, "extensions")

    SipCredentials.announce(tid)
    {:ok, ext}
  end

  ## Devices

  def change_device(attrs \\ %{}), do: Device.changeset(%Device{}, attrs)

  @doc "Adds a device with its own SIP login. Returns `{:ok, device, password}`."
  def add_device(
        %Scope{kind: :tenant, tenant_id: tid} = scope,
        %Extension{tenant_id: tid} = ext,
        attrs,
        actor
      ) do
    result =
      Reservations.write(
        fn -> Scope.run(scope, fn -> ext |> new_device(attrs) |> free_here(ext) end) end,
        actor,
        fn -> Scope.run(scope, fn -> insert_device(ext, attrs, actor) end) end
      )

    with {:ok, _, _} <- result do
      SipCredentials.announce(tid)
      changed({:ok, nil}, tid, "devices")
    end

    result
  end

  defp new_device(ext, attrs) do
    %Device{tenant_id: ext.tenant_id, extension_id: ext.id}
    |> Device.changeset(attrs)
    |> Provisioned.shared_mac()
  end

  # What the database would refuse in `insert_device/3`, asked before a reservation.
  defp free_here(%{valid?: false} = cs, _ext), do: cs

  defp free_here(cs, ext) do
    device = Ecto.Changeset.apply_changes(cs)
    login = Device.username(ext.number, device.label)

    logins =
      from c in SipCredential, where: c.tenant_id == ^ext.tenant_id and c.username == ^login

    cond do
      Repo.exists?(logins) ->
        label_error(cs)

      device.mac && port_used?(device) ->
        Ecto.Changeset.add_error(cs, :mac, "has already been taken")

      true ->
        cs
    end
  end

  defp port_used?(%{mac: mac, port: port}) do
    Repo.exists?(
      from d in Device,
        where: d.mac == ^mac and fragment("coalesce(?, 0)", d.port) == ^(port || 0)
    )
  end

  defp insert_device(ext, attrs, actor) do
    cs = new_device(ext, attrs)

    with {:ok, _} <- Ecto.Changeset.apply_action(cs, :insert),
         label = Ecto.Changeset.get_field(cs, :label),
         {:ok, cred, password} <-
           SipCredentials.insert(
             ext.tenant_id,
             %{username: Device.username(ext.number, label)},
             actor,
             given_password(attrs)
           )
           |> label_taken(cs),
         {:ok, device} <-
           cs |> Ecto.Changeset.put_change(:sip_credential_id, cred.id) |> Repo.insert() do
      device = Provisioned.enable(device, cred, password)

      Repo.insert!(
        Audit.entry(actor, "device.create", device, %{label: device.label, kind: device.kind})
      )

      {:ok, %{device | sip_credential: cred}, password}
    end
  end

  # A password brought along (a migration keeps the old PBX's, so phones need no new one): used
  # when it is 8 to 128 printable characters without spaces; otherwise one is generated.
  defp given_password(attrs) do
    p = attrs[:password] || attrs["password"]
    if is_binary(p) and String.match?(p, ~r/\A[\x21-\x7e]{8,128}\z/), do: p
  end

  def delete_device(%Scope{kind: :tenant, tenant_id: tid} = scope, device_id, actor) do
    result =
      Reservations.delete(fn -> get_device(scope, device_id) end, fn ->
        Scope.run(scope, fn ->
          device =
            Repo.one!(
              from d in Device,
                where: d.id == ^device_id and d.tenant_id == ^tid,
                preload: :sip_credential
            )

          Repo.delete!(device)
          SipCredentials.remove(device.sip_credential, actor)
          Repo.insert!(Audit.entry(actor, "device.delete", device, %{label: device.label}))
          {:ok, device}
        end)
      end)

    SipCredentials.announce(tid)
    changed(result, tid, "devices")
  end

  @doc "One of the organization's devices, with its SIP login; nil when it is not one of them."
  def get_device(%Scope{kind: :tenant, tenant_id: tid} = scope, id) do
    Scope.run(scope, fn ->
      Repo.one(
        from d in Device, where: d.id == ^id and d.tenant_id == ^tid, preload: :sip_credential
      )
    end)
  end

  @doc """
  Sets a device's keys (`QPBX.Core.DeviceKey`: position, extension, label), audited; from now on
  its config sets them (`[]`: every key cleared).
  """
  def save_device_keys(%Scope{kind: :tenant} = scope, device_id, keys, actor)
      when is_list(keys) do
    case get_device(scope, device_id) do
      nil ->
        {:error, :not_found}

      device ->
        Scope.run(scope, fn ->
          device |> Device.keys_changeset(keys) |> Changes.update(actor, "device.keys")
        end)
    end
  end

  @doc """
  Changes a device's kind among desk phone, softphone and mobile app, audited (`device.kind`). An
  analog adapter's kind stays (its ports and provisioning come with it): `{:error, :fixed_kind}`.
  """
  def set_device_kind(%Scope{kind: :tenant} = scope, device_id, kind, actor) do
    case get_device(scope, device_id) do
      nil ->
        {:error, :not_found}

      %Device{kind: from} when from == "ata" or kind not in @app_kinds ->
        {:error, :fixed_kind}

      device ->
        Scope.run(scope, fn ->
          device |> Ecto.Changeset.change(kind: kind) |> Changes.update(actor, "device.kind")
        end)
    end
  end

  @doc "A new SIP password for a device; the old one stops working at once."
  def reset_device_password(%Scope{kind: :tenant, tenant_id: tid} = scope, device_id, actor) do
    device =
      Scope.run(scope, fn ->
        Repo.one!(from d in Device, where: d.id == ^device_id and d.tenant_id == ^tid)
      end)

    {:ok, cred, password} = SipCredentials.reset_password(scope, device.sip_credential_id, actor)
    # A provisioned phone gets it with its next config.
    device = Scope.run(scope, fn -> Provisioned.keep_password(device, cred, password) end)
    {:ok, device, password}
  end

  ## Helpers

  defp within_reseller_limit(true, _cs), do: :ok

  defp within_reseller_limit(false, cs),
    do:
      {:error,
       Ecto.Changeset.add_error(cs, :number, "your provider's limit of extensions is reached")}

  defp within_limit(tenant, cs) do
    case QPBX.Core.effective_limits(tenant)[:max_extensions] do
      nil ->
        :ok

      max ->
        count = Repo.aggregate(from(e in Extension, where: e.tenant_id == ^tenant.id), :count)

        if count < max,
          do: :ok,
          else:
            {:error,
             Ecto.Changeset.add_error(cs, :number, "the plan allows %{max} extensions", max: max)}
    end
  end

  # The SIP username is derived from the label: a clash means the label is taken.
  defp label_taken({:error, %Ecto.Changeset{}}, cs), do: {:error, label_error(cs)}
  defp label_taken(ok, _cs), do: ok

  defp label_error(cs) do
    Ecto.Changeset.add_error(
      cs,
      :label,
      "already used on this extension (or its login is taken)"
    )
  end

  defp changed(result, tid, kind), do: Changes.announce(result, tid, kind)
end
