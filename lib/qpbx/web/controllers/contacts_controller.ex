defmodule QPBX.Web.ContactsController do
  @moduledoc """
  The company phonebook as CSV (tenant admins, #50): the columns the import takes
  (`QPBX.Migration.CSV.Contacts`), numbers the national way, so the file can be edited and
  imported again.
  """
  use QPBX.Web, :controller
  alias QPBX.Core
  alias QPBX.Core.Numbers
  alias QPBX.Web.CSV

  def export(conn, _params) do
    scope = conn.assigns.current_scope

    if Core.User.role(conn.assigns.current_account) == "tenant_admin" do
      rule = Core.number_rule(scope)

      rows =
        for c <- Core.list_contacts(scope),
            do: [
              c.name,
              c.company,
              Enum.map_join(c.numbers, "; ", &Numbers.display(&1, rule)),
              c.speed_dial
            ]

      CSV.send_file(conn, "contacts.csv", [QPBX.Migration.csv_columns(:contacts, scope) | rows])
    else
      conn |> put_status(404) |> text("Not found")
    end
  end
end
