defmodule QPBX.Web.Api.SettingsController do
  @moduledoc """
  Platform settings (platform keys): outgoing email, the sign-in human check, automatic
  updates (`auto_update`: off, notify, security, all; `auto_update_hour`) and push (the
  provider and the gateway's address; tenants have their own tokens); a test email.
  Passwords and secrets can be set but are never returned.
  """
  use QPBX.Web, :api_controller
  alias QPBX.{Core, Notify}
  alias QPBX.Core.{PlatformLimits, PlatformSettings}

  @settings Schemas.of(PlatformSettings, "PlatformSettings")

  def operation(:show),
    do:
      op(
        "Settings",
        "Platform settings (empty values use the installation's)",
        "read",
        :platform,
        response: @settings
      )

  def operation(:update),
    do:
      op(
        "Settings",
        "Change platform settings; applies at once (an empty password or secret keeps the saved one)",
        "admin",
        :platform,
        body: Schemas.input(PlatformSettings, "PlatformSettingsInput"),
        response: @settings
      )

  def operation(:limits),
    do:
      op(
        "Settings",
        "The platform's limits: sign-in, sessions, alerts, API, uploads; on a directory its cells' (directory_...)",
        "read",
        :platform,
        response: Schemas.of(PlatformLimits, "PlatformLimits")
      )

  def operation(:update_limits),
    do:
      op("Settings", "Change the platform's limits; what is not sent stays", "admin", :platform,
        body: Schemas.input(PlatformLimits, "PlatformLimitsInput"),
        response: Schemas.of(PlatformLimits, "PlatformLimits")
      )

  def operation(:test_email),
    do:
      op("Settings", "Send a test email now with the current settings", "admin", :platform,
        body: %{type: "object", required: ["to"], properties: %{to: %{type: "string"}}},
        response: nil
      )

  def operation(:test_syslog),
    do:
      op(
        "Settings",
        "Send a test line to the syslog server in the current settings (204, or 502 with the reason)",
        "admin",
        :platform,
        response: nil
      )

  def show(conn, _), do: data(conn, Core.platform_settings())

  def update(conn, params),
    do: reply(conn, Core.update_platform_settings(params, actor(conn)))

  def limits(conn, _), do: data(conn, shown(Core.platform_limits()))

  def update_limits(conn, params) do
    with {:ok, limits} <- Core.update_platform_limits(params, actor(conn)),
         do: data(conn, shown(limits))
  end

  # A directory's and its cells' own mean nothing anywhere else.
  defp shown(limits) do
    directory = [
      :directory_names_per_cell,
      :directory_taken_per_hour,
      :directory_silent_minutes,
      :move_keep_days
    ]

    hidden =
      cond do
        QPBX.Directory.enabled?() -> []
        QPBX.Directory.Reservations.member?() -> directory
        true -> [:directory_taken_per_organization, :move_mbit_per_second | directory]
      end

    limits |> Schemas.render() |> Map.drop(hidden)
  end

  def test_email(conn, %{"to" => to}) when is_binary(to) do
    case Notify.send_test_email(String.trim(to)) do
      :ok -> send_resp(conn, 204, "")
      {:error, reason} -> reply(conn, {:error, {:bad_gateway, reason}})
    end
  end

  def test_email(conn, _), do: reply(conn, {:error, {:bad_request, "to is required"}})

  def test_syslog(conn, _) do
    case QPBX.Integrations.syslog_test(Core.platform_settings()) do
      :ok -> send_resp(conn, 204, "")
      {:error, reason} -> reply(conn, {:error, {:bad_gateway, reason}})
    end
  end
end
