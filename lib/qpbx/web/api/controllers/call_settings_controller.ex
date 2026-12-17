defmodule QPBX.Web.Api.CallSettingsController do
  @moduledoc "How the company's calls behave (tenant keys): times and tries."
  use QPBX.Web, :api_controller
  alias QPBX.Core
  alias QPBX.Core.CallSettings

  @settings Schemas.of(CallSettings, "CallSettings")
  @input Schemas.input(CallSettings, "CallSettingsInput")

  def operation(:show),
    do: op("Call settings", "How your calls behave", "read", :tenant, response: @settings)

  def operation(:update),
    do:
      op(
        "Call settings",
        "Change how your calls behave; what is not sent stays. Applies to the next call",
        "admin",
        :tenant,
        body: @input,
        response: @settings
      )

  def show(conn, _), do: data(conn, Core.call_settings(scope(conn)))

  def update(conn, params),
    do: reply(conn, Core.save_call_settings(scope(conn), params, actor(conn)))
end
