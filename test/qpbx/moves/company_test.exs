defmodule QPBX.Moves.CompanyTest do
  @moduledoc "A company brought into this cell from another (`QPBX.OldCell`), cut off, brought up to date, and written."
  use QPBX.DataCase, async: false

  alias QPBX.{Core, DirectoryNginx, Fixtures, FullCompany, OldCell, Storage}
  alias QPBX.Moves.{Arrival, Check, Company, Move, Prepare, Tables}

  @moduletag :capture_log
  @actor {:system, "test"}

  # Only for this cell's certificate.
  setup do
    DirectoryNginx.setup_directory()
    DirectoryNginx.join()
  end

  defp column(table, column, id),
    do: Repo.query!("SELECT #{column} FROM #{table} WHERE tenant_id = $1", [uuid(id)]).rows

  defp uuid(id), do: Ecto.UUID.dump!(id)

  defp move(id, address \\ nil),
    do:
      Repo.insert!(%Move{
        id: Ecto.UUID.generate(),
        organization_id: id,
        role: "in",
        peer: "old",
        peer_address: address
      })

  # A company that is in the old cell only.
  defp elsewhere(opts \\ []) do
    tenant = FullCompany.make(opts)
    copy = OldCell.copy(tenant.id)
    OldCell.leave(tenant, copy)
    {tenant, copy}
  end

  defp put(move, copy) do
    for t <- Tables.copied(), lines = copy.rows[t.name] do
      :ok = Arrival.put(move, t, Map.keys(OldCell.buckets(lines)), lines)
    end
  end

  defp asked do
    receive do
      {:asked, question, params} -> [{question, params} | asked()]
    after
      0 -> []
    end
  end

  defp sorted(copy), do: %{copy | rows: Map.new(copy.rows, fn {t, l} -> {t, Enum.sort(l)} end)}

  test "a company comes whole, over a line that is cut again and again: every column, secret and file" do
    tenant = FullCompany.make()
    neighbour = FullCompany.make()
    theirs = OldCell.copy(neighbour.id)
    copy = OldCell.copy(tenant.id)

    for t <- Tables.copied(),
        do: assert(Company.buckets(tenant.id, t) == OldCell.buckets(copy.rows[t.name]))

    empty =
      for {name, [%{"row" => row} | _]} <- copy.rows,
          name != "tenants",
          {column, nil} <- Jason.decode!(row),
          do: "#{name}.#{column}"

    assert Enum.sort(empty) ==
             ~w(api_keys.reseller_id billing_discounts.reseller_id dids.alias_of_id dids.reseller_id passkeys.platform_admin_id passkeys.reseller_admin_id)

    sealed = column("trunks", "password", tenant.id)
    OldCell.leave(tenant, copy)
    assert map_size(copy.files) == 9

    {url, agent} = OldCell.start(copy)
    move = move(tenant.id, url)
    tables = length(Tables.copied())

    # Cut at the rows, then after two answers of files.
    Agent.update(agent, &%{&1 | left: %{"rows" => 20}})
    assert {:error, "the other cell cannot answer"} = Prepare.run(move)
    assert %{rows_done: done, error: "the other" <> _, prepared_at: nil} = Repo.reload!(move)
    assert done > 0
    asked()

    secret = for %{secrets: [_ | _], name: n} <- Tables.copied(), do: n
    plain = tables - length(secret)
    Agent.update(agent, &%{&1 | left: %{"files" => 2}})
    assert {:error, _} = Prepare.run(move)
    # What had come did not come again, but for tables with secrets.
    again = for {"rows", %{"table" => t}} <- asked(), t not in secret, do: t
    assert length(again) < plain
    assert Repo.reload!(move).files_done in 1..8

    Agent.update(agent, &%{&1 | left: %{}})
    assert :ok = Prepare.run(move)
    asked = asked()
    assert for({"rows", %{"table" => t}} <- asked, t not in secret, do: t) == []
    assert Enum.count(asked, &match?({"files", _}, &1)) < 5

    total = copy.rows |> Map.values() |> List.flatten() |> length()

    assert %{
             rows_total: ^total,
             rows_done: ^total,
             files_total: 9,
             files_done: 9,
             files_missing: 0,
             error: nil
           } =
             ready = Repo.reload!(move)

    assert ready.prepared_at

    # Kept aside until now, and no secret readable.
    assert Core.get_tenant(tenant.id) == nil

    refute inspect(Repo.query!("SELECT row, more FROM move_rows").rows, limit: :infinity) =~
             "secret of trunks"

    assert :ok = Arrival.write(move)
    assert sorted(OldCell.copy(tenant.id)) == sorted(copy)
    assert sorted(OldCell.copy(neighbour.id)) == sorted(theirs)

    # Encrypted again, and what the app reads is the secret.
    assert column("trunks", "password", tenant.id) != sealed

    assert [%{password: "secret of trunks.password"}] =
             Repo.all(from t in Core.Trunk, where: t.tenant_id == ^tenant.id)

    # Here now, so it does not come again.
    assert {:error, "this company is in this cell"} = Prepare.run(move)
  end

  test "what changed and what was deleted in the old cell meanwhile, files too; over, nothing stays" do
    {tenant, copy} = elsewhere()
    {url, agent} = OldCell.start(copy)
    move = move(tenant.id, url)
    assert :ok = Prepare.run(move)
    asked()

    [%{"row" => fax}] = copy.rows["faxes"]
    %{"storage_key" => gone, "original_key" => also} = Jason.decode!(fax)
    assert {:ok, _} = Storage.get(gone)

    Agent.update(agent, fn s ->
      s = put_in(s.rows["faxes"], [])
      update_in(s.rows["contacts"], fn [c] -> [%{c | "row" => rename(c["row"])}] end)
    end)

    assert :ok = Prepare.run(move)
    asked = asked()
    assert Enum.count(asked, &match?({"rows", %{"table" => "contacts"}}, &1)) == 1
    refute Enum.any?(asked, &match?({"rows", %{"table" => "cdrs"}}, &1))
    refute Enum.any?(asked, &match?({"files", _}, &1))
    for key <- [gone, also], do: assert(Storage.get(key) == {:error, :enoent})

    assert :ok = Arrival.write(move)
    assert column("contacts", "name", tenant.id) == [["Renamed"]]
    assert column("faxes", "id", tenant.id) == []

    kept = Map.keys(copy.files) -- [gone, also]
    for key <- kept, do: assert({:ok, _} = Storage.get(key))
    # Cancelled before it was here.
    OldCell.leave(tenant, %{files: %{}})
    Repo.update_all(Move, set: [role: "gone"])
    assert :ok = Arrival.drop(%{move | role: "gone"})
    for key <- kept, do: assert(Storage.get(key) == {:error, :enoent})
    assert Repo.aggregate(Move, :count) == 0

    assert %{rows: [[0, 0]]} =
             Repo.query!(
               "SELECT (SELECT count(*) FROM move_rows), (SELECT count(*) FROM move_files)"
             )
  end

  # As PostgreSQL writes it: the digest is of its text.
  defp rename(row) do
    json = row |> Jason.decode!() |> Map.put("name", "Renamed")
    [[text]] = Repo.query!("SELECT $1::jsonb::text", [json]).rows
    text
  end

  test "a file that the old cell cannot read either is counted, and holds nothing up" do
    {tenant, copy} = elsewhere()
    [lost | _] = Map.keys(copy.files)
    {url, _} = OldCell.start(%{copy | files: Map.delete(copy.files, lost)})
    move = move(tenant.id, url)
    assert :ok = Prepare.run(move)
    assert %{files_total: 9, files_done: 9, files_missing: 1} = Repo.reload!(move)
  end

  test "an old cell that sends what it was not asked for harms nobody" do
    neighbour = FullCompany.make()
    theirs = OldCell.copy(neighbour.id)
    {tenant, copy} = elsewhere()

    # Another company's row, among its own.
    {url, agent} = OldCell.start(put_in(copy.rows["contacts"], theirs.rows["contacts"]))
    move = move(tenant.id, url)
    assert {:error, "the other cell sent rows it was not asked for"} = Prepare.run(move)

    # A row of its own that names another company's file.
    [%{"row" => row} = line] = copy.rows["recordings"]
    [%{"row" => other}] = theirs.rows["recordings"]
    [key, victim] = for r <- [row, other], do: Jason.decode!(r)["file_key"]
    spoilt = %{line | "row" => String.replace(row, key, victim)}

    Agent.update(agent, fn s ->
      %{
        s
        | rows: Map.merge(copy.rows, %{"recordings" => [spoilt]}),
          files: Map.put(copy.files, victim, "spoilt")
      }
    end)

    assert {:error, "the other cell names files" <> _} = Prepare.run(move)
    Repo.update_all(Move, set: [role: "gone"])
    Arrival.drop(%{move | role: "gone"})
    assert Storage.get(victim) == {:ok, theirs.files[victim]}

    # No company at all.
    Agent.update(agent, &put_in(&1.rows["tenants"], []))
    move = move(tenant.id, url)
    assert {:error, "this company is not in the other cell"} = Prepare.run(move)
    assert Repo.reload!(move).prepared_at == nil
  end

  test "a move that ends while a file is on its way leaves nothing" do
    {tenant, copy} = elsewhere()
    move = move(tenant.id)
    put(move, copy)
    [{key, plain} | _] = Map.to_list(copy.files)
    :ok = Arrival.expect(move, [key])
    Repo.update_all(Move, set: [role: "gone"])
    assert {:error, "the move was cancelled"} = Arrival.put_file(move, key, plain)
    assert Storage.get(key) == {:error, :enoent}
    assert :ok = Arrival.drop(%{move | role: "gone"})
    assert Repo.reload(move) == nil
  end

  test "a row the database refuses: nothing is written" do
    {tenant, copy} = elsewhere()
    move = move(tenant.id)
    # Its user is missing.
    put(move, put_in(copy.rows["users"], []))

    assert {:error, {:refused, "user_roles: foreign_key_violation"}} = Arrival.write(move)
    assert Core.get_tenant(tenant.id) == nil
  end

  test "what would reach beyond the company is not accepted, whatever the old cell sends" do
    neighbour = FullCompany.make()

    theirs = fn table ->
      column(table, "id", neighbour.id) |> hd() |> hd() |> Ecto.UUID.load!()
    end

    {%{id: reseller}, _} = Fixtures.reseller_admin_fixture()
    admin = Fixtures.platform_admin_fixture()

    {:ok, shared} =
      Core.create_trunk(
        %Core.Scope{kind: :platform},
        %{name: "Shared", auth_mode: "ip", addresses: [%{host: "192.0.2.9"}]},
        @actor
      )

    {tenant, copy} = elsewhere()
    portal = URI.parse(Application.get_env(:qpbx, :portal_url)).host
    bomb = :erlang.term_to_binary(String.duplicate("a", 100_000), [:compressed])

    for {table, changes, what} <- [
          {"trunk_addresses", %{"trunk_id" => shared.id}, "trunk_addresses.trunk_id"},
          {"voicemails", %{"mailbox_id" => theirs.("mailboxes")}, "voicemails.mailbox_id"},
          {"devices", %{"extension_id" => theirs.("extensions")}, "devices.extension_id"},
          {"passkeys", %{"platform_admin_id" => admin.id, "user_id" => nil},
           "passkeys.platform_admin_id"},
          {"passkeys", %{"public_key" => "\\x" <> Base.encode16(bomb)}, "passkeys.public_key"},
          {"dids", %{"reseller_id" => reseller}, "dids.reseller_id"},
          {"firewall_entries", %{"cidr" => "0.0.0.0/0"}, "firewall_entries"},
          {"firewall_entries", %{"cidr" => "not an address"}, "firewall_entries"},
          {"firewall_entries", %{"scope" => "all"}, "firewall_entries"},
          {"trunks", %{"auth_username" => "a\"b"}, "trunks"},
          {"trunks", %{"own_address" => "10.20.30.40;x"}, "trunks"},
          {"tenants", %{"sip_domain" => portal}, "tenants.sip_domain"},
          {"tenants", %{"custom_domain" => neighbour.sip_domain}, "tenants.custom_domain"},
          {"tenants", %{"custom_domain" => "x; rm"}, "tenants.custom_domain"},
          {"tenants", %{"timezone" => "${system(id)}"}, "tenants.timezone"},
          {"sip_credentials", %{"username" => "x\n\nbgapi system id\n\n"},
           "sip_credentials.username"},
          {"sip_credentials", %{"username" => "x\n"}, "sip_credentials.username"},
          {"extensions", %{"forward_always" => "1&system(id)"}, "extensions.forward_always"},
          {"extensions", %{"follow_me_numbers" => ["102", "${x}"]},
           "extensions.follow_me_numbers"},
          {"ring_groups", %{"members" => [%{"type" => "external", "number" => "1,2"}]},
           "ring_groups.members"},
          {"recordings", %{"format" => "../x"}, "recordings.format"},
          {"voice_agents", %{"sip_user" => "a@b"}, "voice_agents"}
        ] do
      move = move(tenant.id, "https://old.example.test")
      put(move, update_in(copy.rows[table], fn [line | _] -> [with_changes(line, changes)] end))
      assert {what, Arrival.write(move)} == {what, {:error, {:not_accepted, what}}}
      assert Core.get_tenant(tenant.id) == nil

      # Nor is a certificate asked for such a name.
      for name <- Map.values(changes),
          table == "tenants",
          do: refute(name in Map.keys(QPBX.Moves.coming_domains()))

      Repo.delete_all(Move)
    end

    # A carrier's address that an IP trunk here has: known before the switch, and refused by it.
    copy =
      put_in(
        copy.rows["trunks"],
        Enum.map(copy.rows["trunks"], &with_changes(&1, %{"auth_mode" => "ip"}))
      )

    move = move(tenant.id)
    put(move, copy)
    refute "trunk_address" in Check.coming(move).stands

    Repo.update_all(from(a in Core.TrunkAddress, where: a.trunk_id == ^shared.id),
      set: [host: "192.0.2.77"]
    )

    assert "trunk_address" in Check.coming(move).stands
    assert {:error, {:not_accepted, "trunk_addresses.host"}} = Arrival.write(move)

    Repo.update_all(from(a in Core.TrunkAddress, where: a.trunk_id == ^shared.id),
      set: [host: "192.0.2.9"]
    )

    assert :ok = Arrival.write(move)
  end

  defp with_changes(%{"row" => row} = line, changes) do
    json = row |> Jason.decode!() |> Map.merge(changes)
    [[text]] = Repo.query!("SELECT $1::jsonb::text", [json]).rows
    %{line | "row" => text}
  end

  test "what was sent about it to the platform's own recipients stays" do
    tenant = FullCompany.make()
    {:ok, notifications} = Tables.fetch("notifications")
    own = Company.buckets(tenant.id, notifications)
    channel = Ecto.UUID.generate()

    Repo.query!(
      "INSERT INTO alert_channels SELECT (jsonb_populate_record(c, jsonb_build_object('id', $2::text, 'tenant_id', NULL))).* FROM alert_channels c WHERE tenant_id = $1",
      [uuid(tenant.id), channel]
    )

    Repo.query!(
      "INSERT INTO notifications SELECT (jsonb_populate_record(n, jsonb_build_object('id', gen_random_uuid(), 'alert_channel_id', $2::text, 'ack_token_hash', NULL))).* FROM notifications n WHERE tenant_id = $1",
      [uuid(tenant.id), channel]
    )

    assert [[2]] = column("notifications", "count(*)", tenant.id)
    assert Company.buckets(tenant.id, notifications) == own
    assert [_] = Company.rows(tenant.id, notifications, Map.keys(own))
  end

  test "files of a company that is here are not removed with a move that is over" do
    {tenant, copy} = elsewhere()
    move = move(tenant.id)
    put(move, copy)
    [{key, plain} | _] = Map.to_list(copy.files)
    :ok = Arrival.expect(move, [key])
    :ok = Arrival.put_file(move, key, plain)
    assert :ok = Arrival.write(move)
    assert :ok = Arrival.drop(%{move | role: "gone"})
    assert Storage.get(key) == {:ok, plain}
  end

  test "routes and numbers on the old cell's own trunk take the one chosen here" do
    [old, new] =
      for {name, host} <- [{"old", "192.0.2.1"}, {"new", "192.0.2.2"}] do
        {:ok, trunk} =
          Core.create_trunk(
            %Core.Scope{kind: :platform},
            %{name: name, auth_mode: "ip", addresses: [%{host: host}]},
            @actor
          )

        trunk.id
      end

    {tenant, copy} =
      elsewhere(with: %{{"route_trunks", "trunk_id"} => old, {"dids", "trunk_id"} => old})

    move = move(tenant.id)
    put(move, copy)

    assert {:error, {:no_trunk, ^old}} = Arrival.write(move)
    assert :ok = Arrival.write(move, %{old => new})
    assert column("route_trunks", "trunk_id", tenant.id) == [[uuid(new)]]
    assert column("dids", "trunk_id", tenant.id) == [[uuid(new)]]
  end
end
