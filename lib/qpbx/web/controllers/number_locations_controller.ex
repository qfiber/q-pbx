defmodule QPBX.Web.NumberLocationsController do
  @moduledoc """
  The address each number's carrier keeps for emergency calls (E911, E112; #62) as CSV, for the
  operator to give the carrier: every company's numbers (platform admins) or the company's own
  (its admins). Columns in English, as a carrier's upload or a script expects; numbers E.164.
  """
  use QPBX.Web, :controller
  alias QPBX.Core
  alias QPBX.Core.Location
  alias QPBX.Web.CSV

  @fields Location.address_fields()

  def export(conn, _params) do
    scope = conn.assigns.current_scope

    if scope.kind == :platform or Core.User.role(conn.assigns.current_account) == "tenant_admin" do
      send_download(conn, {:binary, Enum.map_join(rows(scope), &CSV.line/1)},
        filename: "number-addresses.csv",
        content_type: "text/csv"
      )
    else
      conn |> put_status(404) |> text("Not found")
    end
  end

  @doc false
  def rows(scope) do
    names =
      if scope.kind == :platform,
        do: Map.new(Core.list_tenants(), &{&1.id, &1.name}),
        else: %{scope.tenant_id => Core.get_tenant!(scope.tenant_id).name}

    head = ["number", "company", "location", "source" | Enum.map(@fields, &to_string/1)]

    [
      head ++ ["latitude", "longitude"]
      | for r <- Core.number_locations(scope) do
          l = if r.location, do: Map.from_struct(r.location), else: %{}

          [r.number, names[r.tenant_id], l[:name], r.source || "none" | Enum.map(@fields, &l[&1])] ++
            [l[:latitude], l[:longitude]]
        end
    ]
  end
end
