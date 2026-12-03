defmodule QPBX.Web.AdminIP do
  @moduledoc """
  Keeps the platform administration to the addresses the firewall's admin list allows
  (`QPBX.Firewall.admin_allowed?/1`): any `/platform` path (its login included) and any request
  by a signed-in platform admin answers 404 from elsewhere, as if there were no such page.
  Platform API keys are checked in `QPBX.Web.Api.Auth`, live pages in `QPBX.Web.Auth`.
  """
  @behaviour Plug
  import Plug.Conn
  alias QPBX.Core.PlatformAdmin

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    admin? =
      match?(["platform" | _], conn.path_info) or
        match?(%PlatformAdmin{}, conn.assigns[:current_account])

    if admin? and not QPBX.Firewall.admin_allowed?(conn.remote_ip),
      do: conn |> send_resp(404, "Not Found") |> halt(),
      else: conn
  end
end
