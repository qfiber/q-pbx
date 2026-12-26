defmodule QPBX.Directory.LeaveTest do
  @moduledoc "A cell that leaves its directory, also one that is lost or removed it: `QPBX.Release.directory_leave/0`."
  use QPBX.DataCase, async: false
  import Ecto.Query
  import ExUnit.CaptureIO
  import QPBX.Fixtures
  import QPBX.SharedSettingsHelpers
  alias QPBX.{Core, Directory, DirectoryNginx, Notify, Repo}
  alias QPBX.Core.{AuditLog, Scope}
  alias QPBX.Directory.Membership

  @moduletag :capture_log
  @actor {:system, "t"}
  @platform %Scope{kind: :platform}

  setup do
    DirectoryNginx.setup_directory()
    DirectoryNginx.join()
  end

  defp leave, do: capture_io(fn -> QPBX.Release.directory_leave() end)

  test "a removed cell leaves: what was copied is its own again, and every name stays" do
    prefix("+4490", "premium")
    {:ok, _} = Core.put_number_rule(@platform, %{country_code: "44"}, @actor)
    text = %{"kind" => "test", "locale" => "en", "subject" => "S", "body" => "B"}
    row = plan_row("Basic")
    content = Map.merge(DirectoryNginx.content(), %{"plans" => [row], "email_texts" => [text]})
    tenant = tenant_fixture()
    held = Repo.all(from e in Directory.Entry, select: {e.kind, e.value})
    assert %{settings_error: nil} = DirectoryNginx.copy(content)

    assert Core.update_plan(Core.get_plan!(row["id"]), %{max_users: 5}, @actor) ==
             {:error, :directory}

    # The directory refuses the cell, then is not there at all.
    Repo.update_all(Membership, set: [address: DirectoryNginx.closed()])
    Membership.beat()
    assert "" <> _ = Directory.membership().last_error
    assert {:error, _} = Core.create_api_key(@platform, %{name: "k", scopes: ["read"]}, @actor)

    assert leave() =~ "left https://"
    assert Directory.membership() == nil
    refute Directory.Reservations.member?()
    assert [%{changes: %{"address" => _}}] = Repo.all(where(AuditLog, action: "directory.left"))

    assert {:ok, %{from_directory: false}} =
             Core.update_plan(Core.get_plan!(row["id"]), %{max_users: 5}, @actor)

    assert {:ok, _} =
             Core.delete_number_class(@platform, hd(Core.list_number_classes()).id, @actor)

    assert {:ok, _} = Notify.save_email_template("test", "en", %{subject: "T", body: "B"}, @actor)

    for %{"from_directory" => own} <- copies(), do: refute(own)
    assert Core.get_tenant!(tenant.id).slug == tenant.slug
    assert Repo.all(from e in Directory.Entry, select: {e.kind, e.value}) == held
    assert {:ok, _, _} = Core.create_api_key(@platform, %{name: "k", scopes: ["read"]}, @actor)
    assert leave() =~ "in no directory"

    # A heartbeat still on its way when it left.
    Directory.Reservations.joined_here()
    Membership.beat()
    refute Directory.Reservations.member?()
  end

  test "joining the directory again after leaving: a plan edited meanwhile is not opened silently" do
    row = plan_row("Basic", %{"allowed_destination_classes" => ["local"]})
    content = Map.put(DirectoryNginx.content(), "plans", [row])
    tenant = tenant_fixture()
    assert %{settings_error: nil} = DirectoryNginx.copy(content)
    {:ok, _} = Core.update_tenant(tenant, %{plan_id: row["id"]}, @actor)
    leave()
    Application.put_env(:qpbx, Directory, enabled: true)
    Directory.remove_cell("here", @actor)

    {:ok, _, token} =
      Directory.invite_cell(%{name: "here", address: "https://here.example.test"}, @actor, true)

    {:ok, _} = Directory.join(DirectoryNginx.start(), token, @actor)

    open = [%{row | "allowed_destination_classes" => ["local", "premium"]}]
    m = DirectoryNginx.copy(%{content | "plans" => open})
    assert m.settings_error =~ "plans companies here are on, other than the directory's: Basic"
    assert %{settings_error: nil} = DirectoryNginx.copy(content)
    assert Core.get_plan!(row["id"]).allowed_destination_classes == ["local"]
  end

  defp copies do
    for table <- ~w(plans destination_classes number_classes number_rules email_templates),
        row <- Repo.query!("select from_directory from #{table}").rows,
        do: %{"from_directory" => hd(row)}
  end
end
