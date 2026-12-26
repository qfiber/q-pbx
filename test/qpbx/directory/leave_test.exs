defmodule QPBX.Directory.LeaveTest do
  @moduledoc "A cell that leaves its directory, also one that is lost or removed it: `QPBX.Release.directory_leave/0`."
  use QPBX.DataCase, async: false
  import Ecto.Query
  import ExUnit.CaptureIO
  import QPBX.Fixtures
  import QPBX.SharedSettingsHelpers
  alias QPBX.{Core, Directory, DirectoryNginx, Notify, Repo}
  alias QPBX.Core.{AuditLog, Scope}
  alias QPBX.Directory.{Membership, X509}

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

  test "a directory lost and made anew at the same address: what the last one decided is the cell's own" do
    {:ok, _} = Core.put_number_rule(@platform, %{country_code: "972"}, @actor)
    seeds = DirectoryNginx.content()
    listed = Map.put(seeds, "number_classes", [prefix_row("+9721900", "premium")])
    assert %{settings_error: nil} = DirectoryNginx.copy(listed)
    %{address: address, authority: last} = Directory.membership()

    # The same address, another authority; what join/3 does with its answer.
    anew = X509.authority(X509.new_key())
    refute anew == last
    Repo.update_all(Membership, set: [authority: anew])
    Application.put_env(:qpbx, Directory, enabled: true)
    Directory.remove_cell("here", @actor)

    {:ok, _, token} =
      Directory.invite_cell(%{name: "here", address: "https://here.example.test"}, @actor, true)

    url = DirectoryNginx.start()
    Repo.update_all(Membership, set: [address: url])
    refute url == address
    {:ok, %{address: ^url}} = Directory.join(url, token, @actor)

    assert [%{prefix: "+9721900", from_directory: false}] =
             Enum.filter(Core.list_number_classes(), &(&1.prefix == "+9721900"))

    # Empty there: nothing of the cell's own goes.
    assert %{settings_error: nil} = DirectoryNginx.copy(seeds)

    assert Enum.any?(Core.list_number_classes(), &(&1.prefix == "+9721900"))
  end

  test "each app server's nginx is told that it trusts no directory, and of a rejoined one at once" do
    dir = Path.join(System.tmp_dir!(), "left-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    config = Application.get_env(:qpbx, Directory)

    Application.put_env(
      :qpbx,
      Directory,
      Keyword.merge(config, enabled: false, authority_dir: dir)
    )

    file = Path.join(dir, "authority.pem")
    old = Directory.membership()

    Directory.Reservations.joined()
    assert "-----BEGIN" <> _ = File.read!(file)
    leave()
    assert File.read!(file) == "none\n"

    # The same directory again, within the hour.
    Repo.insert!(old |> Map.from_struct() |> then(&struct(Membership, Map.delete(&1, :__meta__))))
    Directory.Reservations.joined()
    assert "-----BEGIN" <> _ = File.read!(file)

    # An app server that was off when the cell left.
    Repo.delete_all(Membership)
    :persistent_term.erase({Directory.Nginx, :left})
    start_supervised!({Task, fn -> Directory.tell_nginx(10) end})
    {nil, at} = left_for_nginx()
    assert File.read!(file) == "none\n"

    # Root's job took it, but nginx refused the change: again after an hour.
    File.rm!(file)
    Process.sleep(50)
    refute File.exists?(file)
    :persistent_term.put({Directory.Nginx, :left}, {nil, at - 3600})
    assert {nil, again} = left_for_nginx(at - 3600)
    assert again >= at
    assert File.read!(file) == "none\n"
  end

  # What was left last, once it is not the one of `before`.
  defp left_for_nginx(before \\ nil, tries \\ 200) do
    case :persistent_term.get({Directory.Nginx, :left}, nil) do
      {_, at} = left when at != before ->
        left

      _ when tries > 0 ->
        Process.sleep(10)
        left_for_nginx(before, tries - 1)
    end
  end

  defp copies do
    for table <- ~w(plans destination_classes number_classes number_rules email_templates),
        row <- Repo.query!("select from_directory from #{table}").rows,
        do: %{"from_directory" => hd(row)}
  end
end
