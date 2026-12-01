defmodule QPBX.Web.Api.PushSettingsController do
  @moduledoc """
  The tenant's mobile wake-up settings (tenant keys, `QPBX.Core.PushSettings`): the relay token
  (write-only: only its first 8 characters come back), the wait, ringback, and a check with the
  gateway. Which extensions are woken is each extension's `push_wake`.
  """
  use QPBX.Web, :api_controller
  alias QPBX.Core
  alias QPBX.Core.PushSettings

  @tag "Mobile app"
  @out %{
    "x-name": "PushSettings",
    type: "object",
    properties: %{
      token_prefix: %{
        type: ["string", "null"],
        description: "The saved token's first 8 characters"
      },
      token_usable: %{type: "boolean", description: "Saved for the gateway in use"},
      wait_seconds: %{type: "integer"},
      ringback: %{type: "boolean"}
    }
  }

  def operation(:show),
    do: op(@tag, "The mobile wake-up settings", "read", :tenant, response: @out)

  def operation(:update),
    do:
      op(
        @tag,
        "Change them: push_token (from the Meow licence portal, for the tenant's SIP domain; null removes it), wait_seconds (3 to 30), ringback",
        "write",
        :tenant,
        body: %{
          "x-name": "PushSettingsInput",
          type: "object",
          properties: %{
            push_token: %{type: ["string", "null"]},
            wait_seconds: %{type: "integer"},
            ringback: %{type: "boolean"}
          }
        },
        response: @out
      )

  def operation(:check),
    do:
      op(@tag, "Check the saved token with the gateway now (nothing is pushed)", "read", :tenant,
        response: nil
      )

  def show(conn, _), do: data(conn, view(Core.push_settings(scope(conn))))

  def update(conn, params) do
    attrs = Map.take(params, ~w(push_token wait_seconds ringback))

    with {:ok, s} <- Core.put_push_settings(scope(conn), attrs, conn.assigns.api_key),
         do: data(conn, view(s))
  end

  def check(conn, _) do
    case QPBX.Notify.push_test(scope(conn).tenant_id) do
      :ok ->
        send_resp(conn, 204, "")

      {:error, :off} ->
        reply(conn, {:error, {:bad_request, "push is off on this server"}})

      {:error, :no_token} ->
        reply(conn, {:error, {:bad_request, "no token is saved for this gateway"}})

      {:error, reason} ->
        reply(conn, {:error, {:bad_gateway, reason}})
    end
  end

  defp view(%PushSettings{} = s),
    do: %{
      token_prefix: PushSettings.prefix(s),
      token_usable:
        s.push_token != nil and
          s.push_token_host == Core.PlatformSettings.push_host(Core.platform_settings()),
      wait_seconds: s.wait_seconds,
      ringback: s.ringback
    }

  defp scope(conn), do: conn.assigns.current_scope
end
