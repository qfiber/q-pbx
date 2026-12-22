defmodule QPBX.Web.AddressRule do
  @moduledoc """
  Which address each kind of admin page opens on (`docs/RESELLERS.md`, Addresses); elsewhere 404,
  as if there were no such page. `/platform`: not on a company's or reseller's address.
  `/reseller`: on the platform's and the reseller's own, never another's or a company's (the
  sign-in page there takes only that reseller's admins, `QPBX.Web.SessionController`).
  """
  @behaviour Plug
  import Plug.Conn
  alias QPBX.Core
  alias QPBX.Core.{Reseller, ResellerAdmin}

  @impl true
  def init(opts), do: opts

  @impl true
  def call(%{path_info: [area | _]} = conn, _) when area in ["platform", "reseller"] do
    if allowed?(area, Core.address_owner(conn.host), conn.assigns[:current_account]),
      do: conn,
      else: conn |> send_resp(404, "Not Found") |> halt()
  end

  def call(conn, _), do: conn

  defp allowed?(_, nil, _), do: true
  defp allowed?("reseller", %Reseller{id: id}, %ResellerAdmin{reseller_id: rid}), do: id == rid
  defp allowed?("reseller", %Reseller{}, _), do: true
  defp allowed?(_, _, _), do: false
end
