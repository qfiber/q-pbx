defmodule QPBX.Core.Locations do
  @moduledoc """
  A company's locations (`QPBX.Core.Location`, #58) and where its phones are. A call's location
  is the device's office network's (the one its registration address is in), else the device's
  own, else its extension's, else the company's default. Changes are audited and publish
  `LocationChanged`.
  """
  import Ecto.Query
  alias QPBX.Core.{Audit, Changes, Device, Did, Extension, IP, Location, NumberLocations, Owned}
  alias QPBX.Core.Scope
  alias QPBX.Events
  alias QPBX.Events.LocationChanged
  alias QPBX.Repo

  def list(%Scope{kind: :tenant, tenant_id: tid} = scope),
    do:
      Scope.run(scope, fn ->
        Repo.all(from l in Location, where: l.tenant_id == ^tid, order_by: [l.name, l.id])
      end)

  def get!(%Scope{kind: :tenant, tenant_id: tid} = scope, id),
    do: Scope.run(scope, fn -> Repo.get_by!(Location, id: id, tenant_id: tid) end)

  def change(%Location{} = l \\ %Location{}, attrs \\ %{}), do: Location.changeset(l, attrs)

  def create(%Scope{kind: :tenant, tenant_id: tid} = scope, attrs, actor) do
    before = NumberLocations.by_number(tid)

    Scope.run(scope, fn ->
      %Location{tenant_id: tid}
      |> changeset(attrs)
      |> one_default()
      |> Changes.insert(actor, "location.create")
    end)
    |> published(tid, "created", before)
  end

  def update(
        %Scope{kind: :tenant, tenant_id: tid} = scope,
        %Location{tenant_id: tid} = l,
        attrs,
        actor
      ) do
    before = NumberLocations.by_number(tid)

    Scope.run(scope, fn ->
      l |> changeset(attrs) |> one_default() |> Changes.update(actor, "location.update")
    end)
    |> published(tid, "updated", before)
  end

  def delete(%Scope{kind: :tenant, tenant_id: tid} = scope, %Location{tenant_id: tid} = l, actor) do
    before = NumberLocations.by_number(tid)

    Scope.run(scope, fn ->
      Changes.delete(Ecto.Changeset.change(l), actor, "location.delete", %{name: l.name})
    end)
    |> published(tid, "deleted", before)
  end

  # The call-back number is one of the company's numbers.
  defp changeset(%Location{tenant_id: tid} = l, attrs) do
    cs = Location.changeset(l, attrs)

    case Ecto.Changeset.get_change(cs, :callback_number) do
      nil ->
        cs

      number ->
        if Repo.exists?(from d in Did, where: d.tenant_id == ^tid and d.number == ^number),
          do: cs,
          else:
            Ecto.Changeset.add_error(
              cs,
              :callback_number,
              "is not one of this organization's numbers"
            )
    end
  end

  # A new default replaces the old one.
  defp one_default(cs) do
    if cs.valid? and Ecto.Changeset.get_change(cs, :is_default) == true do
      Ecto.Changeset.prepare_changes(cs, fn cs ->
        cs.repo.update_all(
          from(l in Location, where: l.tenant_id == ^cs.data.tenant_id and l.is_default),
          set: [is_default: false]
        )

        cs
      end)
    else
      cs
    end
  end

  # `numbers`: those whose carrier address (#62) the change moved.
  defp published({:ok, l} = ok, tid, change, before) do
    moved = NumberLocations.moved(before, NumberLocations.by_number(tid))
    publish(tid, change, location_id: l.id, numbers: moved)
    ok
  end

  defp published(other, _tid, _change, _before), do: other

  defp publish(tid, change, fields),
    do:
      Events.publish(
        struct!(
          LocationChanged,
          [tenant_id: tid, change: change, at: DateTime.utc_now()] ++ fields
        )
      )

  @doc "Adds an error to the changeset's `location_id` unless it is empty or one of tenant `tid`'s."
  def validate(cs, tid), do: Owned.validate(cs, :location_id, Location, tid)

  @doc "Announces an extension's new location (after its update committed)."
  def extension_moved(%Extension{} = e),
    do: publish(e.tenant_id, "extension", location_id: e.location_id, extension_id: e.id)

  @doc "Sets the location of a device (nil: none of its own), audited."
  def set_device(%Scope{kind: :tenant, tenant_id: tid} = scope, device_id, location_id, actor) do
    Scope.run(scope, fn ->
      with %Device{} = d <- Repo.get_by(Device, id: device_id, tenant_id: tid),
           cs = d |> Ecto.Changeset.change(location_id: location_id) |> validate(tid),
           {:ok, d} <- Changes.update(cs, actor, "device.location") do
        {:ok, d}
      else
        nil -> {:error, :not_found}
        error -> error
      end
    end)
    |> tap(fn
      {:ok, d} -> publish(tid, "device", location_id: d.location_id, device_id: d.id)
      _ -> nil
    end)
  end

  @doc """
  A device login of tenant `tid` registered from `address` (text: an IP, or a SIP URI with one;
  nil once it is gone): it is now at the location whose office network holds that address, or
  none. Returns the location id when that changed, else nil.
  """
  def registered(tid, login, address) do
    with %Device{} = d <- device_by_login(tid, login) do
      found = located(tid, ip_of(address))

      if found != d.network_location_id do
        d = d |> Ecto.Changeset.change(network_location_id: found) |> Repo.update!()

        Repo.insert!(
          Audit.entry({:system, "registration"}, "device.network_location", d, %{
            location_id: found
          })
        )

        {l, _} = of_device(d)
        publish(tid, "device", location_id: l && l.id, device_id: d.id)
      end
    end

    :ok
  end

  defp device_by_login(tid, login) do
    Repo.one(
      from d in Device,
        join: c in assoc(d, :sip_credential),
        where: d.tenant_id == ^tid and c.username == ^login
    )
  end

  defp located(_tid, nil), do: nil

  defp located(tid, ip) do
    Repo.all(
      from l in Location, where: l.tenant_id == ^tid and l.networks != ^[], order_by: l.name
    )
    |> Enum.find_value(&(Location.covers?(&1, ip) && &1.id))
  end

  # "sip:198.51.100.7:5060;transport=udp", "sip:u@[2001:db8::1]:5061" or a bare address.
  defp ip_of(nil), do: nil

  defp ip_of(text) do
    host =
      case Regex.run(~r/\[([0-9a-fA-F:.]+)\]|(?:@|sips?:)?([0-9.]+)(?::\d+)?(?:;|$)/, text) do
        [_, v6] when v6 != "" -> v6
        [_, "", v4] -> v4
        _ -> text
      end

    case IP.parse(host) do
      {:ok, ip} -> ip
      :error -> nil
    end
  end

  @doc """
  Where a device is now (read from the database): `{location, source}`, source `:network`, `:device`, `:extension` or
  `:default`; `{nil, nil}` when none is known.
  """
  def of_device(%Device{} = d) do
    # Read again: an office network may have moved it since the caller loaded it.
    d = Repo.preload(Repo.get!(Device, d.id), :extension)
    ext_location = d.extension && d.extension.location_id

    Enum.find_value(
      [network: d.network_location_id, device: d.location_id, extension: ext_location],
      {default(d.tenant_id), :default},
      fn {src, id} -> found(id, src) end
    )
    |> then(fn {l, src} -> if l, do: {l, src}, else: {nil, nil} end)
  end

  defp found(nil, _src), do: nil

  defp found(id, src) do
    case Repo.get(Location, id) do
      nil -> nil
      l -> {l, src}
    end
  end

  @doc "Where the device with SIP login `login` of tenant `tid` is (`of_device/1`); `{nil, nil}` for no such device."
  def of_login(tid, login) do
    case device_by_login(tid, login) do
      nil -> {nil, nil}
      d -> of_device(d)
    end
  end

  @doc "Who rings on the company's emergency calls: `%{type, id}` (both nil: nobody)."
  def emergency_notify(%Scope{kind: :tenant, tenant_id: tid}) do
    t = Repo.get!(QPBX.Core.Tenant, tid)
    %{type: t.emergency_notify_type, id: t.emergency_notify_id}
  end

  @doc "Sets who rings on the company's emergency calls (an extension or ring group of its own; type nil: nobody), audited."
  def set_emergency_notify(%Scope{kind: :tenant, tenant_id: tid} = scope, attrs, actor) do
    Scope.run(scope, fn ->
      cs = QPBX.Core.Tenant.emergency_notify_changeset(Repo.get!(QPBX.Core.Tenant, tid), attrs)

      schema =
        if Ecto.Changeset.get_field(cs, :emergency_notify_type) == "ring_group",
          do: QPBX.Core.RingGroup,
          else: Extension

      cs
      |> Owned.validate(:emergency_notify_id, schema, tid)
      |> Changes.update(actor, "tenant.emergency_notify")
    end)
    |> Changes.announce(tid, "emergency_notify")
  end

  @doc "The company's default location, or nil."
  def default(tid), do: Repo.one(from l in Location, where: l.tenant_id == ^tid and l.is_default)

  @doc """
  What an emergency call could not give a location for (#60): with no default location, the
  extensions without one, the devices without one of their own, their network's or their
  extension's, and the numbers no location has as its call-back number, so a carrier keeping
  addresses by number (#62) has none for them (`%{extensions: [%{id, number, name}], devices:
  [%{id, label, extension}], numbers: [number]}`). A default covers everything: all empty.
  """
  def unlocated(%Scope{kind: :tenant, tenant_id: tid} = scope) do
    Scope.run(scope, fn ->
      if default(tid) do
        %{extensions: [], devices: [], numbers: []}
      else
        %{
          extensions:
            Repo.all(
              from e in Extension,
                where: e.tenant_id == ^tid and is_nil(e.location_id),
                order_by: e.number,
                select: %{id: e.id, number: e.number, name: e.name}
            ),
          devices:
            Repo.all(
              from d in Device,
                join: e in Extension,
                on: e.id == d.extension_id,
                where:
                  d.tenant_id == ^tid and is_nil(d.location_id) and
                    is_nil(d.network_location_id) and is_nil(e.location_id),
                order_by: [e.number, d.inserted_at],
                select: %{id: d.id, label: d.label, extension: e.number}
            ),
          numbers: for(%{location: nil} = r <- NumberLocations.list(scope), do: r.number)
        }
      end
    end)
  end
end
