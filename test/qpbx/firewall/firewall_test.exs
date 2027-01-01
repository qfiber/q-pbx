defmodule QPBX.FirewallTest do
  # Not async: the shared sandbox lets the Sync process (started by the app) use the DB too.
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.Core.AuditLog
  alias QPBX.Firewall
  alias QPBX.Firewall.{Entry, Sets, Sync}

  @actor {:system, "test"}

  setup do
    QPBX.FakeHelper.reset()
    :ok
  end

  # Every change broadcasts an event; Sync.status/0 returns once the Sync process has
  # handled it, so nothing touches the DB after the test's sandbox is gone.
  defp create(attrs, actor),
    do: tap(Firewall.create_entry(attrs, actor), fn _ -> Sync.status() end)

  defp settle_delete(e, actor),
    do: tap(Firewall.delete_entry(e, actor), fn _ -> Sync.status() end)

  defp entry(attrs) do
    {:ok, e} =
      create(
        Enum.into(attrs, %{level: "platform", kind: "allow", scope: "all", reason: "test"}),
        @actor
      )

    e
  end

  describe "entries" do
    test "creating one is audited and the desired sets follow scope and family" do
      e = entry(cidr: "198.51.100.0/24", scope: "all")
      entry(cidr: "2001:db8::/48", scope: "sip")
      entry(cidr: "192.0.2.66", kind: "block", scope: "sip")

      assert Repo.get_by!(AuditLog, action: "firewall_entry.create", target_id: e.id)

      desired = Sets.desired(Firewall.list_entries())
      assert desired["allow_ssh_v4"] == ["198.51.100.0/24"]
      assert desired["allow_sip_v4"] == ["198.51.100.0/24"]
      assert desired["allow_https_v4"] == ["198.51.100.0/24"]
      assert desired["allow_sip_v6"] == ["2001:db8::/48"]
      assert desired["block_sip_v4"] == ["192.0.2.66"]
      assert desired["block_ssh_v4"] == []
      assert map_size(desired) == 16
    end

    test "validation: duplicates, levels, expiry in the past" do
      entry(cidr: "198.51.100.1")

      assert {:error, cs} =
               create(
                 %{
                   level: "platform",
                   kind: "allow",
                   scope: "all",
                   cidr: "198.51.100.1",
                   reason: "x"
                 },
                 @actor
               )

      assert errors_on(cs)[:level] || errors_on(cs)[:cidr] || errors_on(cs)[:kind]

      past = DateTime.add(DateTime.utc_now(), -60)

      assert {:error, cs} =
               create(
                 %{
                   level: "platform",
                   kind: "allow",
                   scope: "all",
                   cidr: "198.51.100.2",
                   reason: "x",
                   expires_at: past
                 },
                 @actor
               )

      assert errors_on(cs)[:expires_at]

      assert {:error, cs} =
               create(
                 %{level: "platform", kind: "allow", scope: "all", cidr: "nope", reason: "x"},
                 @actor
               )

      assert errors_on(cs)[:cidr]
    end

    test "tenant entries: SIP allow only, narrow prefixes only" do
      t = tenant_fixture()
      base = %{level: "tenant", tenant_id: t.id, kind: "allow", scope: "sip", reason: "office"}
      assert {:ok, _} = create(Map.put(base, :cidr, "203.0.113.0/24"), @actor)
      assert {:error, cs} = create(Map.put(base, :cidr, "0.0.0.0/0"), @actor)
      assert errors_on(cs)[:cidr]

      assert {:error, cs} =
               create(
                 %{base | scope: "ssh"} |> Map.put(:cidr, "203.0.113.9"),
                 @actor
               )

      assert errors_on(cs)[:scope]

      assert {:error, cs} =
               create(
                 %{base | kind: "block"} |> Map.put(:cidr, "203.0.113.9"),
                 @actor
               )

      assert errors_on(cs)[:kind]

      assert {:error, cs} =
               create(
                 %{base | level: "tenant", tenant_id: nil} |> Map.put(:cidr, "203.0.113.9"),
                 @actor
               )

      assert errors_on(cs)[:tenant_id]

      assert {:error, cs} =
               create(Map.merge(base, %{scope: "login", cidr: "203.0.113.9"}), @actor)

      assert errors_on(cs)[:scope]
    end

    test "sign-in limit entries: platform allow only, in no nftables set" do
      e = entry(cidr: "198.51.100.5", scope: "login")
      assert Firewall.allowlisted?({198, 51, 100, 5}, "login")
      refute Firewall.allowlisted?({198, 51, 100, 5}, "https")
      refute Entry.management?(e)
      assert Sets.desired([e]) |> Map.values() |> Enum.all?(&(&1 == []))

      assert {:error, cs} =
               create(
                 %{
                   level: "platform",
                   kind: "block",
                   scope: "login",
                   cidr: "192.0.2.1",
                   reason: "x"
                 },
                 @actor
               )

      assert errors_on(cs)[:kind]

      # "all" and "https" entries no longer imply it.
      entry(cidr: "198.51.100.6", scope: "all")
      entry(cidr: "198.51.100.7", scope: "https")
      refute Firewall.allowlisted?({198, 51, 100, 6}, "login")
      refute Firewall.allowlisted?({198, 51, 100, 7}, "login")
    end

    test "the last management entry cannot be removed" do
      a = entry(cidr: "198.51.100.1", scope: "ssh")
      b = entry(cidr: "198.51.100.2", scope: "all")
      sip_only = entry(cidr: "198.51.100.3", scope: "sip")

      assert {:ok, _} = settle_delete(a, @actor)
      assert {:error, :last_management_entry} = settle_delete(b, @actor)
      assert {:ok, _} = settle_delete(sip_only, @actor)

      # An expiring entry does not count as a replacement.
      entry(
        cidr: "198.51.100.4",
        scope: "all",
        expires_at: DateTime.add(DateTime.utc_now(), 3600)
      )

      assert {:error, :last_management_entry} = settle_delete(b, @actor)
      assert Repo.get_by!(AuditLog, action: "firewall_entry.delete", target_id: a.id)
    end
  end

  describe "sync" do
    test "replaces every managed set through the helper and drops expired entries" do
      entry(cidr: "198.51.100.0/24", scope: "ssh")

      soon =
        entry(
          cidr: "192.0.2.10",
          kind: "block",
          scope: "https",
          expires_at: DateTime.add(DateTime.utc_now(), 3600)
        )

      assert %{errors: [], skipped: []} = Sync.reconcile()
      sets = QPBX.FakeHelper.sets()
      assert sets["allow_ssh_v4"] == ["198.51.100.0/24"]
      assert sets["block_https_v4"] == ["192.0.2.10"]
      assert sets["allow_sip_v4"] == []
      assert map_size(sets) == 16

      Repo.update!(
        Ecto.Changeset.change(soon,
          expires_at: DateTime.add(DateTime.utc_now(), -1) |> DateTime.truncate(:second)
        )
      )

      Sync.reconcile()
      assert QPBX.FakeHelper.sets()["block_https_v4"] == []
    end

    test "never empties the SSH allow sets when the database has no management entry" do
      entry(cidr: "192.0.2.10", kind: "block", scope: "sip")
      entry(cidr: "192.0.2.11", scope: "login")
      assert %{skipped: ["allow_ssh_v4", "allow_ssh_v6"]} = Sync.reconcile()
      refute Map.has_key?(QPBX.FakeHelper.sets(), "allow_ssh_v4")

      # An SSH-only management entry (what the installer seeds) is enough.
      entry(cidr: "198.51.100.1", scope: "ssh")
      assert %{skipped: []} = Sync.reconcile()
      assert QPBX.FakeHelper.sets()["allow_ssh_v4"] == ["198.51.100.1"]
    end

    test "a cell's servers without the app get the same sets" do
      entry(cidr: "198.51.100.0/24", scope: "ssh")
      old = Application.get_env(:qpbx, QPBX.Firewall)
      Application.put_env(:qpbx, QPBX.Firewall, Keyword.put(old, :remote_hosts, ["10.0.0.3"]))
      on_exit(fn -> Application.put_env(:qpbx, QPBX.Firewall, old) end)

      assert %{errors: []} = Sync.reconcile()
      assert QPBX.FakeHelper.sets("10.0.0.3") == QPBX.FakeHelper.sets()
      assert QPBX.FakeHelper.sets("10.0.0.3")["allow_ssh_v4"] == ["198.51.100.0/24"]

      QPBX.FakeHelper.fail_with("unreachable")
      assert {"10.0.0.3/allow_ssh_v4", "unreachable"} in Sync.reconcile().errors
    end

    test "helper errors are reported, not raised" do
      entry(cidr: "198.51.100.1", scope: "ssh")
      QPBX.FakeHelper.fail_with("nft: boom")
      assert %{errors: [{_, "nft: boom"} | _]} = Sync.reconcile()
    end

    test "a change is broadcast and the running Sync process applies it" do
      # entry/1 publishes the event and waits for the running Sync process to handle it.
      entry(cidr: "203.0.113.50", scope: "ssh")
      assert QPBX.FakeHelper.sets()["allow_ssh_v4"] == ["203.0.113.50"]
    end
  end

  test "a failed sync is tried again soon (an upgrade restarts the helper)" do
    saved = Application.get_env(:qpbx, Firewall)
    Application.put_env(:qpbx, Firewall, Keyword.put(saved, :retry_after, 20))
    on_exit(fn -> Application.put_env(:qpbx, Firewall, saved) end)

    QPBX.FakeHelper.reset()
    assert %{errors: []} = Sync.run_now()
    QPBX.FakeHelper.fail_with(:closed)
    assert %{errors: [_ | _]} = Sync.run_now()
    QPBX.FakeHelper.reset()
    Process.sleep(100)
    assert %{errors: []} = Sync.status()
  end
end
