defmodule QPBX.Core.DevicePush do
  @moduledoc """
  A device's UnifiedPush address (#28): the standard WebPush subscription a Meow phone copies
  from Settings > Waking up for calls (`{"endpoint": ..., "keys": {"p256dh": ..., "auth": ...}}`),
  pasted per device (which also turns on its extension's `push_wake`). Kept encrypted on the device (`push_platform` "unifiedpush", `push_token`
  the subscription as JSON): its keys are what make the phone trust a message. Call control
  wakes the device by posting to it (`QPBX.Notify.Push.WebPush`), straight from the server,
  without the push relay.
  """
  import Ecto.Query
  alias QPBX.Core.{Changes, Device, Extension, Scope}
  alias QPBX.Repo

  @platform "unifiedpush"

  @type target :: %{
          device_id: Ecto.UUID.t(),
          login: String.t(),
          endpoint: String.t(),
          p256dh: String.t(),
          auth: String.t()
        }

  @doc """
  The subscription in `text`, checked: an `https://` endpoint (at most 2,048 characters), a
  P-256 public key (65 bytes, uncompressed) and a 16-byte auth secret, both base64url.
  """
  @spec parse(String.t()) ::
          {:ok, %{endpoint: String.t(), p256dh: String.t(), auth: String.t()}} | :error
  def parse(text) when is_binary(text) do
    with {:ok,
          %{"endpoint" => "https://" <> _ = endpoint, "keys" => %{"p256dh" => p, "auth" => a}}}
         when byte_size(endpoint) <= 2048 and is_binary(p) and is_binary(a) <-
           Jason.decode(String.trim(text)),
         {:ok, <<4, _::binary-size(64)>>} <- Base.url_decode64(p, padding: false),
         {:ok, <<_::binary-size(16)>>} <- Base.url_decode64(a, padding: false) do
      {:ok, %{endpoint: endpoint, p256dh: p, auth: a}}
    else
      _ -> :error
    end
  end

  def parse(_), do: :error

  @doc """
  Sets a device's UnifiedPush address from the pasted `text` (nil or "": removed), audited.
  `{:error, changeset}` when it is not one.
  """
  def put(%Scope{kind: :tenant, tenant_id: tid} = scope, device_id, text, actor) do
    scope
    |> Scope.run(fn ->
      case Repo.one(from d in Device, where: d.id == ^device_id and d.tenant_id == ^tid) do
        nil -> {:error, :not_found}
        device -> save(device, text, actor)
      end
    end)
    # The extension's push_wake reaches call control's cache.
    |> Changes.announce(tid, "extensions")
  end

  defp save(device, text, actor) do
    with {:ok, device} <- device |> changeset(text) |> Changes.update(actor, "device.push") do
      if set?(device), do: wake_extension(device.extension_id, actor)
      {:ok, device}
    end
  end

  # A phone that wakes by push is useless while its extension does not wake phones.
  defp wake_extension(ext_id, actor) do
    case Repo.get!(Extension, ext_id) do
      %Extension{push_wake: true} ->
        :ok

      ext ->
        {:ok, _} =
          ext
          |> Ecto.Changeset.change(push_wake: true)
          |> Changes.update(actor, "extension.update")
    end
  end

  defp changeset(device, text) when text in [nil, ""],
    do: Ecto.Changeset.change(device, push_platform: nil, push_token: nil)

  defp changeset(device, text) do
    case parse(text) do
      {:ok, s} ->
        json = Jason.encode!(%{endpoint: s.endpoint, keys: %{p256dh: s.p256dh, auth: s.auth}})
        Ecto.Changeset.change(device, push_platform: @platform, push_token: json)

      :error ->
        device
        |> Ecto.Changeset.change()
        |> Ecto.Changeset.add_error(:push_token, "is not a UnifiedPush address")
    end
  end

  @doc "Whether a device has a UnifiedPush address."
  def set?(%Device{push_platform: p}), do: p == @platform

  @doc "Whether any device of the tenant wakes through UnifiedPush (call control asks before a dial)."
  def any?(tenant_id),
    do:
      Repo.exists?(
        from d in Device, where: d.tenant_id == ^tenant_id and d.push_platform == @platform
      )

  @doc "The devices of extension `number` with a UnifiedPush address, for a wake-up."
  @spec targets(Ecto.UUID.t(), String.t()) :: [target()]
  def targets(tenant_id, number) do
    from(d in Device,
      join: e in Extension,
      on: e.id == d.extension_id,
      where: d.tenant_id == ^tenant_id and e.number == ^number and d.push_platform == @platform,
      select: {d.id, d.label, d.push_token}
    )
    |> Repo.all()
    |> Enum.flat_map(fn {id, label, json} ->
      case parse(json) do
        {:ok, s} -> [Map.merge(s, %{device_id: id, login: Device.username(number, label)})]
        :error -> []
      end
    end)
  end

  @doc "Drops a device's address the push server called gone (404, 410): the phone has a new one."
  def gone(device_id, actor) do
    case Repo.get(Device, device_id) do
      nil ->
        :ok

      d ->
        d
        |> Ecto.Changeset.change(push_platform: nil, push_token: nil)
        |> Changes.update(actor, "device.push_gone")
    end

    :ok
  end
end
