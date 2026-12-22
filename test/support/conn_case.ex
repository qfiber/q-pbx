defmodule QPBX.Web.ConnCase do
  @moduledoc """
  This module defines the test case to be used by
  tests that require setting up a connection.

  Such tests rely on `Phoenix.ConnTest` and also
  import other functionality to make it easier
  to build common data structures and query the data layer.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test. If you are using
  PostgreSQL, you can even run database tests asynchronously
  by setting `use QPBX.Web.ConnCase, async: true`, although
  this option is not recommended for other databases.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      # The default endpoint for testing
      @endpoint QPBX.Web.Endpoint

      use QPBX.Web, :verified_routes

      # Import conveniences for testing with connections
      import Plug.Conn
      import Phoenix.ConnTest
      import QPBX.Web.ConnCase
    end
  end

  import Phoenix.ConnTest

  import QPBX.Fixtures,
    only: [password: 0, tenant_fixture: 0, totp_code: 1, totp_enabled: 1, user_fixture: 2]

  use QPBX.Web, :verified_routes
  @endpoint QPBX.Web.Endpoint

  @doc """
  `conn` signed in as `account` with password and two-factor: `{conn, account}`. The account
  comes back with two-factor on. Platform admins sign in at `/platform/login` unless told.
  """
  def signed_in(conn, account, login_path \\ nil) do
    login_path = login_path || login_path(account)
    {account, secret} = totp_enabled(account)
    conn = post(conn, login_path, login: %{email: account.email, password: password()})
    conn = post(recycle(conn), ~p"/2fa", totp: %{code: totp_code(secret)})
    {recycle(conn), account}
  end

  @doc "`signed_in/3` when only the conn is needed."
  def signed_in_conn(conn, account, login_path \\ nil),
    do: conn |> signed_in(account, login_path) |> elem(0)

  @doc "Setup: a new tenant and its admin, signed in: `%{conn, tenant, admin, scope}`."
  def sign_in_tenant_admin(%{conn: conn}) do
    tenant = tenant_fixture()
    {conn, admin} = signed_in(conn, user_fixture(tenant, "tenant_admin"))
    %{conn: conn, tenant: tenant, admin: admin, scope: QPBX.Core.scope_for(admin)}
  end

  defp login_path(%QPBX.Core.PlatformAdmin{}), do: ~p"/platform/login"
  defp login_path(%QPBX.Core.ResellerAdmin{}), do: ~p"/reseller/login"
  defp login_path(_account), do: ~p"/login"

  setup tags do
    QPBX.DataCase.setup_sandbox(tags)
    {:ok, conn: Phoenix.ConnTest.build_conn()}
  end
end
