defmodule QPBX.Web.AdminIPTest do
  # Not async: firewall changes wake the Sync process, which shares the sandbox.
  use QPBX.Web.ConnCase, async: false
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Firewall
  alias QPBX.Firewall.{AdminAccess, Sync}

  @actor {:system, "test"}
  @office {198, 51, 100, 7}
  @home {203, 0, 113, 9}

  setup do
    QPBX.FakeHelper.reset()
    :ok
  end

  defp add(attrs, ip \\ nil) do
    attrs = Enum.into(attrs, %{level: "platform", kind: "allow", reason: "test"})
    tap(Firewall.create_entry(attrs, @actor, ip), fn _ -> Sync.status() end)
  end

  # As nginx sends it (recycle keeps the address the last request ended with).
  defp from(conn, ip),
    do:
      %{conn | remote_ip: {127, 0, 0, 1}}
      |> put_req_header("x-real-ip", ip |> :inet.ntoa() |> to_string())

  describe "AdminAccess.allowed?/2" do
    defp e(kind, scope, cidr), do: %{level: "platform", kind: kind, scope: scope, cidr: cidr}

    test "open to all until an admin allow entry exists, then only to allowed addresses" do
      assert AdminAccess.allowed?(@home, [])
      assert AdminAccess.allowed?(@home, [e("allow", "all", "198.51.100.0/24")])

      list = [e("allow", "admin", "198.51.100.0/24"), e("allow", "all", "192.0.2.1")]
      assert AdminAccess.allowed?(@office, list)
      assert AdminAccess.allowed?({192, 0, 2, 1}, list)
      refute AdminAccess.allowed?(@home, list)
    end

    test "an admin block refuses an address; an allow entry wins over it" do
      refute AdminAccess.allowed?(@home, [e("block", "admin", "203.0.113.0/24")])

      assert AdminAccess.allowed?(@home, [
               e("block", "admin", "203.0.113.0/24"),
               e("allow", "all", "203.0.113.9")
             ])

      # Tenant office IPs never count.
      refute AdminAccess.allowed?(@home, [
               e("allow", "admin", "198.51.100.7"),
               %{e("allow", "sip", "203.0.113.9") | level: "tenant"}
             ])
    end
  end

  describe "the lockout guard" do
    test "an admin entry that leaves out the person adding it is refused, then allowed" do
      assert {:error, :admin_lockout} =
               add(%{kind: "block", scope: "admin", cidr: "203.0.113.0/24"}, @home)

      assert {:error, :admin_lockout} = add(%{scope: "admin", cidr: "198.51.100.7"}, @home)
      assert Firewall.list_entries() == []

      assert {:ok, _} = add(%{scope: "admin", cidr: "203.0.113.9"}, @home)
      assert {:ok, office} = add(%{scope: "admin", cidr: "198.51.100.7"}, @home)

      del = fn e -> tap(Firewall.delete_entry(e, @actor, @home), fn _ -> Sync.status() end) end
      mine = Enum.find(Firewall.list_entries(), &(&1.cidr == "203.0.113.9"))

      # Their own address while another stays: refused. Someone else's: fine. The last admin
      # entry: fine too (the admin pages are open to all again).
      assert {:error, :admin_lockout} = del.(mine)

      assert {:ok, _} = del.(office)
      assert {:ok, _} = del.(mine)
      assert Firewall.list_entries() == []
    end

    test "admin entries stay out of nftables" do
      {:ok, _} = add(%{scope: "admin", cidr: "198.51.100.7"})
      assert QPBX.FakeHelper.sets() |> Map.values() |> List.flatten() == []
    end
  end

  describe "the platform administration from elsewhere" do
    setup do
      {:ok, _} = add(%{scope: "admin", cidr: "198.51.100.7"})
      :ok
    end

    test "its login answers 404; the companies' login still works", %{conn: conn} do
      assert conn |> from(@home) |> get(~p"/platform/login") |> response(404)
      assert conn |> from(@home) |> post(~p"/platform/login", login: %{}) |> response(404)
      assert conn |> from(@office) |> get(~p"/platform/login") |> html_response(200)
      assert conn |> from(@home) |> get(~p"/login") |> html_response(200)
    end

    test "a signed-in platform admin's cookie is refused from elsewhere", %{conn: conn} do
      admin = platform_admin_fixture()
      secret = Core.new_totp_secret()
      {:ok, admin} = Core.enable_totp(admin, secret, totp_code(secret, -1))
      QPBX.Repo.update!(Ecto.Changeset.change(admin, totp_last_used_at: ~U[2000-01-01 00:00:00Z]))

      conn =
        conn
        |> from(@office)
        |> post(~p"/platform/login", login: %{email: admin.email, password: password()})

      conn =
        conn |> recycle() |> from(@office) |> post(~p"/2fa", totp: %{code: totp_code(secret)})

      assert conn |> recycle() |> from(@office) |> get(~p"/platform") |> html_response(200)
      assert conn |> recycle() |> from(@home) |> get(~p"/platform") |> response(404)
      assert conn |> recycle() |> from(@home) |> get(~p"/2fa") |> response(404)
    end

    test "platform API keys answer 404 from elsewhere; company keys work", %{conn: conn} do
      {:ok, _, platform} =
        Core.create_api_key(%Core.Scope{kind: :platform}, %{name: "p", scopes: ~w(read)}, @actor)

      tenant_scope = Core.scope_for(user_fixture(tenant_fixture()))

      {:ok, _, company} =
        Core.create_api_key(tenant_scope, %{name: "t", scopes: ~w(read)}, @actor)

      call = fn token, ip ->
        conn
        |> from(ip)
        |> put_req_header("authorization", "Bearer " <> token)
        |> put_req_header("accept", "application/json")
        |> get(~p"/v1/me")
      end

      assert %{"error" => %{"code" => "not_found"}} = call.(platform, @home) |> json_response(404)
      assert call.(platform, @office) |> json_response(200)
      assert call.(company, @home) |> json_response(200)
    end
  end
end
