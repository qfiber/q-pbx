defmodule QPBX.Web.Api.ExtensionController do
  @moduledoc """
  Extensions and their devices (tenant keys), through the same Core functions the portal
  uses. A device's SIP password is returned once, when it is added or reset.
  """
  use QPBX.Web, :api_controller
  alias QPBX.{Core, Telephony}
  alias QPBX.Core.{Device, Extension}
  alias QPBX.Web.Api.Error

  @ext Schemas.of(Extension, "Extension")
  @input Schemas.input(Extension, "ExtensionInput", ~w(number name))
  @device Schemas.of(Device, "Device")
  @with_password %{type: "object", properties: %{data: @device, sip_password: %{type: "string"}}}

  def operation(:index),
    do:
      op("Extensions", "List extensions", "read", :tenant,
        params: Page.params(),
        response: {:list, @ext}
      )

  def operation(:show), do: op("Extensions", "Get an extension", "read", :tenant, response: @ext)

  def operation(:registrations),
    do:
      op(
        "Extensions",
        "Each device's registration state and recent attempts (result: registered, unregistered, wrong_password, unknown_device, forbidden, rate_limited, refused, no_answer)",
        "read",
        :tenant,
        response: {:list, %{type: "object"}}
      )

  def operation(:create),
    do:
      op("Extensions", "Create an extension", "write", :tenant,
        body: @input,
        status: 201,
        response: @ext
      )

  def operation(:update),
    do:
      op("Extensions", "Change an extension (numbers in E.164)", "write", :tenant,
        body: Schemas.input(Extension, "ExtensionChange"),
        response: @ext
      )

  def operation(:delete),
    do:
      op("Extensions", "Delete an extension with its devices and voicemail", "write", :tenant,
        response: nil
      )

  def operation(:add_device),
    do:
      op(
        "Extensions",
        "Add a device; the SIP password is in this response only",
        "write",
        :tenant,
        body: Schemas.input(Device, "DeviceInput", ["kind"]),
        status: 201,
        response: {:raw, @with_password}
      )

  def operation(:delete_device),
    do:
      op("Extensions", "Remove a device (its SIP login stops at once)", "write", :tenant,
        response: nil
      )

  def operation(:reset_device),
    do:
      op("Extensions", "New SIP password for a device, in this response only", "write", :tenant,
        response: {:raw, @with_password}
      )

  def operation(:device_keys),
    do:
      op(
        "Extensions",
        "Set a provisioned phone's keys (busy lamps); its next fetch brings them",
        "write",
        :tenant,
        body: %{
          type: "object",
          required: ["keys"],
          properties: %{keys: Schemas.of(Device, "Device").properties.keys}
        },
        response: @device
      )

  def operation(:update_device),
    do:
      op(
        "Extensions",
        "Change a device's kind (desk phone, softphone, mobile app; an analog adapter's stays) or its location (one of the company's, null for its extension's; an office network it registers from still wins)",
        "write",
        :tenant,
        body: %{
          type: "object",
          properties: %{
            kind: %{type: "string", enum: ~w(desk_phone softphone mobile)},
            location_id: %{type: ["string", "null"], format: "uuid"}
          }
        },
        response: @device
      )

  def operation(:device_push),
    do:
      op(
        "Extensions",
        "Set a mobile app's UnifiedPush address (the WebPush subscription Meow copies); calls then wake it straight from the server, and its extension wakes phones",
        "write",
        :tenant,
        body: %{
          type: "object",
          required: ["address"],
          properties: %{
            address: %{
              type: "string",
              description:
                ~s({"endpoint": "https://…", "keys": {"p256dh": "…", "auth": "…"}}; never returned)
            }
          }
        },
        response: @device
      )

  def operation(:delete_device_push),
    do:
      op("Extensions", "Remove a device's UnifiedPush address", "write", :tenant,
        response: @device
      )

  def operation(:provision_device),
    do:
      op(
        "Extensions",
        "Tell a provisioned phone to fetch its settings now (SIP NOTIFY check-sync)",
        "write",
        :tenant,
        response: nil
      )

  def index(conn, params), do: paged(conn, Core.list_extensions(scope(conn)), params)

  # Another tenant's id is simply not found (tenant filter and row-level security).
  def show(conn, %{"id" => id}), do: data(conn, Core.get_extension!(scope(conn), id))

  def registrations(conn, %{"id" => id}) do
    ext = Core.get_extension!(scope(conn), id)

    json(conn, %{
      data:
        for d <- ext.devices do
          username = d.sip_credential.username

          %{attempts: attempts, state: state} =
            QPBX.Telephony.device_registrations(scope(conn), username)

          %{
            device_id: d.id,
            username: username,
            state: state,
            attempts:
              for a <- attempts do
                {result, code} =
                  case a.result do
                    {:refused, c, _} -> {:refused, c}
                    r -> {r, nil}
                  end

                %{
                  at: a.at,
                  from: a.from,
                  user_agent: a.user_agent,
                  result: result,
                  status: code,
                  expires: a.expires
                }
              end
          }
        end
    })
  end

  def create(conn, params) do
    with {:ok, ext} <- Core.create_extension(scope(conn), params, actor(conn)),
         do: data(conn, Core.get_extension!(scope(conn), ext.id), 201)
  end

  def update(conn, %{"id" => id} = params) do
    ext = Core.get_extension!(scope(conn), id)

    with {:ok, _} <-
           Core.update_extension(scope(conn), ext, Map.drop(params, ["id"]), actor(conn)),
         do: data(conn, Core.get_extension!(scope(conn), id))
  end

  def delete(conn, %{"id" => id}) do
    ext = Core.get_extension!(scope(conn), id)
    # Its voicemail first: messages and greetings are files the database cascade cannot remove.
    :ok = Telephony.delete_mailbox(scope(conn), ext.id, actor(conn))
    reply(conn, Core.delete_extension(scope(conn), ext, actor(conn)), 204)
  end

  def add_device(conn, %{"extension_id" => id} = params) do
    ext = Core.get_extension!(scope(conn), id)

    with {:ok, device, password} <-
           Core.add_device(scope(conn), ext, Map.drop(params, ["extension_id"]), actor(conn)),
         do: with_password(conn, device, password, 201)
  end

  def delete_device(conn, %{"id" => id}),
    do: reply(conn, Core.delete_device(scope(conn), id, actor(conn)), 204)

  def device_keys(conn, %{"id" => id, "keys" => keys}) when is_list(keys) do
    with {:ok, _} <- Core.save_device_keys(scope(conn), id, keys, actor(conn)),
         do: data(conn, Core.get_device(scope(conn), id))
  end

  def device_keys(_conn, _), do: bad_request({:error, "keys: a list"})

  def update_device(conn, %{"id" => id} = params)
      when is_map_key(params, "kind") or is_map_key(params, "location_id") do
    with {:ok, _} <-
           if(params["kind"],
             do: Core.set_device_kind(scope(conn), id, params["kind"], actor(conn)),
             else: {:ok, nil}
           ),
         {:ok, _} <- device_location(conn, id, params) do
      data(conn, Core.get_device(scope(conn), id))
    end
  end

  def update_device(_conn, _),
    do: bad_request({:error, "kind: desk_phone, softphone or mobile; or location_id"})

  defp device_location(conn, id, %{"location_id" => loc}) when is_binary(loc) or is_nil(loc),
    do: Core.set_device_location(scope(conn), id, loc, actor(conn))

  defp device_location(_conn, _id, %{"location_id" => _}),
    do: bad_request({:error, "location_id: an id or null"})

  defp device_location(_conn, _id, _), do: {:ok, nil}

  def device_push(conn, %{"id" => id, "address" => address}) when is_binary(address) do
    with {:ok, _} <- Core.put_device_push(scope(conn), id, address, actor(conn)),
         do: data(conn, Core.get_device(scope(conn), id))
  end

  def device_push(_conn, _), do: bad_request({:error, "address: the push address as text"})

  def delete_device_push(conn, %{"id" => id}) do
    with {:ok, _} <- Core.put_device_push(scope(conn), id, nil, actor(conn)),
         do: data(conn, Core.get_device(scope(conn), id))
  end

  # 202: the phone was told; it fetches and applies its settings on its own.
  def provision_device(conn, %{"id" => id}) do
    case QPBX.Provisioning.provision_now(scope(conn), id) do
      :ok ->
        send_resp(conn, 202, "")

      {:error, :no_mac} ->
        Error.send(
          conn,
          422,
          "not_provisioned",
          "The device has no MAC, so it is not provisioned."
        )

      {:error, :not_registered} ->
        Error.send(
          conn,
          409,
          "not_registered",
          "The phone is not registered, so it cannot be told."
        )

      {:error, {:refused, codes}} ->
        Error.send(conn, 409, "refused", "The phone refused the request.", %{sip_codes: codes})

      {:error, :not_found} = e ->
        e
    end
  end

  def reset_device(conn, %{"id" => id}) do
    with {:ok, device, password} <- Core.reset_device_password(scope(conn), id, actor(conn)),
         do: with_password(conn, device, password, 200)
  end

  defp with_password(conn, device, password, status) do
    device =
      Enum.find(
        Core.get_extension!(scope(conn), device.extension_id).devices,
        &(&1.id == device.id)
      )

    conn |> put_status(status) |> json(%{data: Schemas.render(device), sip_password: password})
  end
end
