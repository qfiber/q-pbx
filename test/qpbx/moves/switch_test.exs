defmodule QPBX.Moves.SwitchTest do
  @moduledoc "The switch: what the directory's row says, the pause in the old cell, and the company in the new one, or not at all."
  use QPBX.DataCase, async: false

  alias QPBX.{Core, Directory, DirectoryNginx, Fixtures, FullCompany, OldCell, Telephony}
  alias QPBX.Core.{Reservations, Scope}
  alias QPBX.Directory.{Cell, Entry}
  alias QPBX.Moves.{Arrival, Check, Follow, Move, Prepare, Switch}

  @moduletag :capture_log
  @actor {:system, "test"}

  # This installation is the directory and its cell `here`.
  setup do
    DirectoryNginx.setup_directory()
    DirectoryNginx.join()
    here = Repo.one!(Cell)

    {:ok, there, _} =
      Directory.invite_cell(%{name: "there", address: "https://there.example.test"}, @actor)

    there =
      there |> Ecto.Changeset.change(joined_at: now(), fingerprint: "ab") |> Repo.update!()

    %{here: here, there: there}
  end

  defp named(cell, id \\ Ecto.UUID.generate()) do
    for {kind, value} <- [{"slug", "c"}, {"number", "+97231"}] do
      Repo.insert!(%Entry{
        kind: kind,
        value: "#{value}#{System.unique_integer([:positive])}",
        cell_id: cell.id,
        organization_id: id,
        ticket: 1
      })
    end

    id
  end

  defp cell_of(id),
    do:
      Repo.all(
        from e in Entry, where: e.organization_id == ^id, distinct: true, select: e.cell_id
      )

  defp row(id), do: Enum.find(Directory.list_moves(), &(&1.id == id))

  defp back(id, fields),
    do: Repo.update_all(from(m in Directory.Move, where: m.id == ^id), set: fields)

  defp now, do: DateTime.utc_now(:second)
  defp ago(minutes), do: DateTime.add(now(), -minutes, :minute)

  # What a cell says; the answer about this move.
  defp says(cell, id, said) do
    {:ok, %{moves: moves}} = Directory.moves_of(cell, [Map.put(said, "id", id)])
    Enum.find(moves, &(&1.id == id))
  end

  defp prepared(more \\ %{}),
    do: Map.merge(%{"prepared_at" => "now", "trunks" => [], "stands" => []}, more)

  # A move that is prepared and asked for: a first try.
  defp moving(%{here: here, there: there}, attrs \\ %{}) do
    {:ok, %{id: id}} = here |> named() |> Directory.start_move("there", @actor)
    says(here, id, %{"trunks" => []})
    says(there, id, prepared())
    {:ok, %{state: "moving", try: 1}} = Directory.switch_move(id, attrs, @actor)
    id
  end

  describe "the directory" do
    test "switches once, in order, for the cell it goes to only",
         %{here: here, there: there} = c do
      id = moving(c)
      org = row(id).organization_id
      assert %{state: "moving", try: 1, hold: false} = says(here, id, %{"trunks" => []})
      assert {:error, :not_found} = Directory.switch_move(id, %{}, @actor)

      # Not before both did their part, nor for another try or cell.
      assert {:error, :refused} = Directory.move_over(there, id, 1)
      assert %{hold: false} = says(here, id, %{"trunks" => [], "ready" => 1})
      assert %{hold: false} = says(there, id, prepared(%{"ready" => 0}))
      assert %{hold: false} = says(there, id, prepared(%{"ready" => 1}))
      assert {:error, :refused} = Directory.move_over(there, id, 1)
      assert %{hold: true, end_calls: false} = says(here, id, %{"trunks" => []})
      assert %{hold: true} = says(here, id, %{"trunks" => [], "ready" => 1})
      assert %{hold: true, role: "in"} = says(there, id, prepared(%{"ready" => 1}))
      assert {:error, :refused} = Directory.move_over(here, id, 1)
      assert {:error, :refused} = Directory.move_over(there, id, 2)
      assert {:error, :refused} = Directory.move_over(there, "x", 1)
      assert cell_of(org) == [here.id]

      assert :ok = Directory.move_over(there, id, 1)
      assert :ok = Directory.move_over(there, id, 1)
      assert cell_of(org) == [there.id]
      assert %{state: "moved", arrived_at: nil} = row(id)

      # For good.
      assert {:error, :not_found} = Directory.cancel_move(id, @actor)
      assert {:error, :refused} = Directory.give_up_move(there, id, 1, "no")
      back(id, held_at: ago(600))
      assert %{state: "moved"} = says(here, id, %{})

      # Its first list after it does not have the company yet: the names stay all the same.
      later = System.os_time(:microsecond) + 60_000_000
      assert {:ok, _} = Directory.replace_names(there, [], later, true)
      assert cell_of(org) == [there.id]
      assert %{state: "moved"} = says(there, id, prepared(%{"arrived" => true}))
      assert %{arrived_at: %DateTime{}} = row(id)
      assert {:ok, _} = Directory.replace_names(there, [], later, true)
      assert cell_of(org) == []
    end

    test "says what stands in the way", %{here: here, there: there} do
      {:ok, %{id: id}} = here |> named() |> Directory.start_move("there", @actor)

      refused = fn attrs ->
        assert {:error, {:blocked, blocked}} = Directory.switch_move(id, attrs, @actor)
        blocked
      end

      assert [%{code: "not_prepared"}] = refused.(%{})
      [ours, theirs] = [Ecto.UUID.generate(), Ecto.UUID.generate()]
      says(here, id, %{"trunks" => [%{"id" => ours, "name" => "Carrier\n1"}, %{"id" => "x"}, 1]})
      assert [%{code: "not_prepared"}, %{code: "trunks", names: ["Carrier 1"]}] = refused.(%{})

      says(
        there,
        id,
        prepared(%{
          "stands" => ["emergency", "nonsense"],
          "trunks" => [%{"id" => theirs, "name" => "B"}]
        })
      )

      assert [%{code: "emergency"}] = refused.(%{trunks: %{ours => theirs}})
      says(there, id, prepared(%{"trunks" => [%{"id" => theirs, "name" => "B"}]}))
      assert [%{code: "trunks"}] = refused.(%{trunks: %{ours => ours}})

      for attrs <- [%{wait_minutes: -1}, %{pause_minutes: 0}, %{pause_minutes: 121}, %{trunks: 1}],
          do: assert({:error, %Ecto.Changeset{}} = Directory.switch_move(id, attrs, @actor))

      assert %{state: "preparing", begin_at: nil} = row(id)

      # At a time: what then stands in the way ends it.
      asked = %{trunks: %{ours => theirs}, begin_at: DateTime.add(now(), 3600)}
      assert {:ok, %{state: "preparing"}} = Directory.switch_move(id, asked, @actor)
      back(id, begin_at: ago(1))

      assert %{state: "preparing"} =
               says(there, id, prepared(%{"stands" => ["plan"], "trunks" => []}))

      assert %{begin_at: nil, problem: "something stands in the way: plan, trunks"} = row(id)

      says(there, id, prepared(%{"trunks" => [%{"id" => theirs, "name" => "B"}]}))
      {:ok, _} = Directory.switch_move(id, asked, @actor)
      back(id, begin_at: ago(1))

      assert %{state: "moving", trunks: %{^ours => ^theirs}} =
               says(there, id, prepared(%{"trunks" => [%{"id" => theirs, "name" => "B"}]}))
    end

    test "ends a try that takes too long or fails, and the next one starts anew",
         %{here: here, there: there} = c do
      id = moving(c, %{wait_minutes: 5})
      says(there, id, prepared(%{"ready" => 1}))
      back(id, ready_at: ago(6))
      assert %{state: "moving"} = says(here, id, %{"trunks" => []})
      back(id, ready_at: ago(7))
      assert %{state: "preparing", hold: false} = says(here, id, %{"trunks" => []})
      assert %{problem: "it had calls" <> _} = row(id)

      # What was said of the first try does not count for the second.
      {:ok, _} = Directory.switch_move(id, %{wait_minutes: 5, end_calls: true}, @actor)
      assert %{try: 2, problem: nil} = row(id)
      assert %{hold: false} = says(there, id, prepared(%{"ready" => 1}))
      says(there, id, prepared(%{"ready" => 2}))
      assert %{end_calls: false} = says(here, id, %{"trunks" => [], "ready" => 1})
      back(id, ready_at: ago(5))
      assert %{end_calls: true, hold: true} = says(here, id, %{"trunks" => []})
      says(here, id, %{"trunks" => [], "ready" => 2})

      # Too late is noticed by the switch itself.
      back(id, held_at: ago(10))
      assert {:error, :refused} = Directory.move_over(there, id, 2)
      assert %{state: "preparing", problem: "the pause took too long"} = row(id)

      {:ok, _} = Directory.switch_move(id, %{}, @actor)
      assert {:error, :refused} = Directory.give_up_move(there, id, 2, "old news")
      assert :ok = Directory.give_up_move(there, id, 3, "no")
      assert %{state: "preparing", problem: "no"} = row(id)

      # More names than the new cell may hold.
      {:ok, _} = Directory.switch_move(id, %{}, @actor)
      says(there, id, prepared(%{"ready" => 4}))
      says(here, id, %{"trunks" => [], "ready" => 4})
      Repo.update_all(Core.PlatformLimits, set: [directory_names_per_cell: 1])
      assert {:error, :refused} = Directory.move_over(there, id, 4)
      assert %{state: "preparing", problem: "its names" <> _} = row(id)
      assert cell_of(row(id).organization_id) == [here.id]
    end
  end

  test "the directory has the old cell remove its copy: after some days, or when asked, and for good",
       %{here: here, there: there} = c do
    id = moving(c)
    org = row(id).organization_id
    says(there, id, prepared(%{"ready" => 1}))
    says(here, id, %{"trunks" => [], "ready" => 1})
    :ok = Directory.move_over(there, id, 1)
    there |> Ecto.Changeset.change(last_seen_at: now()) |> Repo.update!()

    # Not before it runs in the new cell.
    assert {:error, :not_found} = Directory.remove_move_copy(id, @actor)
    assert %{remove: false, address: "https://there" <> _} = says(here, id, %{})
    phones = %{"online" => 2, "away" => ["100"]}
    dns = [%{"name" => "c.example.test", "here" => true, "addresses" => ["192.0.2.1"]}, 1]
    arrived = %{"arrived" => true, "phones" => phones, "dns" => dns}
    says(there, id, prepared(arrived))
    says(there, id, prepared(%{"arrived" => true}))
    assert %{said: %{"phones" => ^phones, "dns" => [%{"here" => true}]}} = row(id)

    assert %{remove: false} = says(here, id, %{"calls" => 3, "last_call" => "today"})
    assert %{old_said: %{"calls" => 3, "last_call" => "today"}} = row(id)
    back(id, arrived_at: ago(7 * 24 * 60))
    assert %{remove: true} = says(here, id, %{})
    back(id, arrived_at: now())
    assert %{remove: false} = says(here, id, %{})
    assert {:ok, _} = Directory.remove_move_copy(id, @actor)
    assert %{remove: true} = says(here, id, %{})

    # The copy may be needed while the new cell is away.
    there |> Ecto.Changeset.change(last_seen_at: ago(11)) |> Repo.update!()
    assert %{remove: false} = says(here, id, %{})
    there |> Ecto.Changeset.change(last_seen_at: now()) |> Repo.update!()

    says(here, id, %{"removed" => true})
    assert %{removed_at: %DateTime{}, old_said: %{"last_call" => "today"}} = row(id)
    assert says(there, id, %{}) == nil
    # The old cell hears it again: restored from a backup, it would have the company.
    assert %{state: "moved", remove: true} = says(here, id, %{})

    # Until the company came back.
    back(id, inserted_at: ago(60), moved_at: ago(60))
    {:ok, %{id: again}} = Directory.start_move(org, "here", @actor)
    assert %{state: "moved"} = says(here, id, %{})
    back(again, state: "moved", moved_at: now(), arrived_at: now())
    assert says(here, id, %{}) == nil

    # Not on to a third cell while the one before has a copy.
    {:ok, third, _} =
      Directory.invite_cell(%{name: "third", address: "https://third.example.test"}, @actor)

    third |> Ecto.Changeset.change(joined_at: now(), fingerprint: "ef") |> Repo.update!()
    Repo.update_all(from(e in Entry, where: e.organization_id == ^org), set: [cell_id: here.id])
    assert {:error, :old_copy} = Directory.start_move(org, "third", @actor)

    # Back: the cell it goes to has that copy, which goes first.
    {:ok, %{id: back}} = Directory.start_move(org, "there", @actor)
    assert %{remove_asked: true} = row(again)
    back(again, removed_at: now())
    {:ok, _} = Directory.cancel_move(back, @actor)

    # Gone on, the cell it was in first still hears of it until it is back there.
    {:ok, %{id: on}} = Directory.start_move(org, "third", @actor)
    back(on, state: "moved", moved_at: now(), arrived_at: now())
    assert %{state: "moved"} = says(there, again, %{})
  end

  test "a new cell that lost the company again keeps the old one's copy; one without its old cell is left alone",
       %{here: here, there: there} = c do
    id = moving(c)
    says(there, id, prepared(%{"ready" => 1}))
    says(here, id, %{"trunks" => [], "ready" => 1})
    :ok = Directory.move_over(there, id, 1)
    there |> Ecto.Changeset.change(last_seen_at: now()) |> Repo.update!()
    says(there, id, prepared(%{"arrived" => true}))
    assert {:ok, _} = Directory.remove_move_copy(id, @actor)
    assert %{remove: true} = says(here, id, %{})
    says(there, id, prepared(%{"arrived" => false}))
    assert %{arrived_at: nil} = row(id)
    assert %{remove: false} = says(here, id, %{})

    # The old cell is removed: what it still sends is asked for no more, once the company is there.
    here |> Ecto.Changeset.change(removed_at: now()) |> Repo.update!()
    assert %{role: "in"} = says(there, id, prepared(%{"arrived" => false}))
    says(there, id, prepared(%{"arrived" => true}))
    assert says(there, id, prepared(%{"arrived" => true})) == nil
  end

  test "names that are not the company's own in the old cell do not go along",
       %{here: here, there: there} = c do
    id = moving(c)
    org = row(id).organization_id
    other = named(there)
    says(there, id, prepared(%{"ready" => 1}))
    says(here, id, %{"trunks" => [], "ready" => 1})

    digests = fn org ->
      for e <- Repo.all(from e in Entry, where: e.organization_id == ^org),
          do: Core.name_digest(e)
    end

    assert {:error, :refused} =
             Directory.move_over(there, id, 1, digests.(org) ++ digests.(other))

    assert %{state: "preparing", problem: "its names" <> _} = row(id)
    assert cell_of(org) == [here.id]
    {:ok, _} = Directory.switch_move(id, %{}, @actor)
    says(there, id, prepared(%{"ready" => 2}))
    says(here, id, %{"trunks" => [], "ready" => 2})
    # One sent twice, as by two ports of one adapter, is one name.
    assert :ok = Directory.move_over(there, id, 2, digests.(org) ++ digests.(org))
  end

  describe "the old cell" do
    setup %{there: there} do
      tenant = Fixtures.tenant_fixture()
      scope = %Scope{kind: :tenant, tenant_id: tenant.id}
      {:ok, %{id: id}} = Directory.start_move(tenant.id, "there", @actor)
      # It hears of it, then says what it knows.
      :ok = Follow.look()
      :ok = Follow.look()
      says(there, id, prepared())
      {:ok, _} = Directory.switch_move(id, %{}, @actor)
      says(there, id, prepared(%{"ready" => 1}))
      %{tenant: tenant, scope: scope, id: id}
    end

    defp settled(tenant),
      do:
        Repo.update_all(from(t in Core.Tenant, where: t.id == ^tenant.id),
          set: [moving_at: ago(1)]
        )

    test "waits for its calls, pauses it, and goes on when the switch fails", c do
      admin = Fixtures.user_fixture(c.tenant)
      call = Fixtures.live_call_fixture(c.tenant.id, "100", "101")

      emergency =
        Fixtures.live_call_fixture(c.tenant.id, "102", "112", %{
          emergency: true,
          extension_id: Ecto.UUID.generate()
        })

      :ok = Follow.look()
      assert %{moving_at: nil} = Core.get_tenant(c.tenant.id)
      Fixtures.end_live_call(call)
      wait_until(fn -> Telephony.at_work(c.tenant.id) == 0 end)

      :ok = Follow.look()
      assert Core.suspended?(Core.get_tenant!(c.tenant.id))

      assert {:error, :moving} =
               Core.create_extension(c.scope, %{number: "150", name: "New"}, admin)

      assert Core.list_extensions(c.scope) == []
      assert {:error, :moving} = Core.delete_tenant(Core.get_tenant!(c.tenant.id), admin)
      assert c.tenant.slug in for(%{kind: "slug", value: v} <- Reservations.all(), do: v)

      # Records of the last calls come in first.
      :ok = Follow.look()
      assert %{held_at: nil} = row(c.id)
      settled(c.tenant)
      :ok = Follow.look()
      :ok = Follow.look()
      assert %{held_at: %DateTime{}} = row(c.id)

      # The directory does not answer: it stays as it is.
      address = Directory.membership().address
      Repo.update_all(Directory.Membership, set: [address: DirectoryNginx.closed()])
      :ok = Follow.look()
      assert Core.suspended?(Core.get_tenant!(c.tenant.id))
      Repo.update_all(Directory.Membership, set: [address: address])

      :ok = Directory.give_up_move(c.there, c.id, 1, "no")
      :ok = Follow.look()
      refute Core.suspended?(Core.get_tenant!(c.tenant.id))
      assert {:ok, _} = Core.create_extension(c.scope, %{number: "150", name: "New"}, admin)
      Fixtures.end_live_call(emergency)
    end

    test "knows that it is gone, and never takes it back", c do
      :ok = Follow.look()
      settled(c.tenant)
      :ok = Follow.look()
      :ok = Follow.look()
      assert :ok = Directory.move_over(c.there, c.id, 1)
      :ok = Follow.look()
      assert %{moved_to: "there"} = gone = Core.get_tenant!(c.tenant.id)
      # Its people hear from the new cell, and a passkey signs them in there.
      alert = %{kind: "test", key: "x", title: "x", message: "x", tenant_id: c.tenant.id}
      assert {:ok, nil} = QPBX.Notify.raise_alert(alert)
      refute Core.Passkeys.origin_ok?("https://" <> c.tenant.sip_domain, c.tenant.sip_domain)
      assert Core.suspended?(gone)
      assert Reservations.all() |> Enum.filter(&(&1.organization == c.tenant.id)) == []

      Core.resume_tenant_here(c.tenant.id)
      {:ok, _} = Directory.leave(@actor)
      :ok = Follow.look()
      assert Repo.all(Move) == []
      assert %{moved_to: "there", moving_at: %DateTime{}} = Core.get_tenant!(c.tenant.id)
    end

    test "sends its phones, faxes and certificate to the new one, and removes its copy when told",
         c do
      {:ok, own} =
        Core.create_trunk(
          %Core.Scope{kind: :platform},
          %{name: "Ours", auth_mode: "ip", addresses: [%{host: "192.0.2.7"}]},
          @actor
        )

      full =
        FullCompany.make(with: %{{"devices", "keys"} => [], {"dids", "trunk_id"} => own.id})

      id = full.id
      files = OldCell.copy(id).files
      {:ok, _} = Directory.cancel_move(c.id, @actor)
      {:ok, %{id: move}} = Directory.start_move(id, "there", @actor)

      domain = fn ->
        "SELECT key_value FROM kamailio.domains WHERE key_name = $1"
        |> Repo.query!(["moving:" <> full.sip_domain])
        |> Map.fetch!(:rows)
      end

      trunk = Repo.get_by!(Core.Trunk, tenant_id: id)
      trunk |> Ecto.Changeset.change(auth_mode: "registration", enabled: true) |> Repo.update!()
      trunks = fn -> Enum.count(Core.registration_trunks(), &(&1.tenant_id == id)) end

      assert domain.() == []
      :ok = Follow.look()
      assert domain.() == [["out"]]
      :ok = Follow.look()
      assert %{old_said: %{"trunks" => trunks_used}} = row(move)
      assert trunks_used == [%{"id" => own.id, "name" => "Ours"}]
      assert trunks.() == 1
      token = "abc_DEF-123"
      url = "http://there.example.test/.well-known/acme-challenge/#{token}"
      assert QPBX.Moves.challenge_url(full.sip_domain, token) == url
      assert QPBX.Moves.challenge_url(full.sip_domain, "../x") == nil
      assert QPBX.Moves.challenge_url(c.tenant.sip_domain, token) == nil

      late = fn since ->
        QPBX.Moves.answer("ab", "late", %{
          "move" => move,
          "shape" => QPBX.Moves.Company.shape(),
          "since" => since
        })
      end

      assert late.(nil) == {:error, :invalid_request}

      :ok = Core.hold_tenant(id)
      back(move, state: "moved", moved_at: now())
      :ok = Follow.look()

      assert %{moved_to: "there", moved_address: "https://there.example.test"} =
               Core.get_tenant(id)

      assert domain.() == [["gone"]]
      assert trunks.() == 0

      device = Repo.get_by!(Core.Device, tenant_id: id)
      settings = &QPBX.Provisioning.Settings.build(&1, "https://here.example.test")

      with %{} = d <- Core.provisioning_device(device.mac),
           do: assert(%{prov_url: "https://there.example.test/prov", proxies: nil} = settings.(d))

      assert {:error, "450" <> _} =
               QPBX.Fax.ByMail.recipient("0501234567@fax.#{full.sip_domain}")

      # A call that still came here, half an hour ago.
      long_ago = DateTime.add(now(), -3600)
      Repo.update_all(from(t in Core.Tenant, where: t.id == ^id), set: [moving_at: long_ago])
      cdr = Repo.get_by!(Telephony.Cdr, tenant_id: id)
      at = ago(20)

      Repo.update_all(from(x in Telephony.Cdr, where: x.tenant_id == ^id),
        set: [inserted_at: at, started_at: at, leg: "a", direction: "inbound"]
      )

      :ok = Follow.look()
      assert %{old_said: %{"calls" => 1, "last_call" => "20" <> _}} = row(move)
      assert {:ok, %{rows: %{"cdrs" => [%{"row" => line}]}, until: until}} = late.(nil)
      assert line =~ cdr.id
      assert {:ok, %{rows: %{"cdrs" => []}}} = late.(until)
      assert late.("1; DROP") == {:error, :invalid_request}

      # Not until the new cell must have that one.
      back(move, arrived_at: now(), remove_asked: true)
      Repo.update_all(from(x in Cell, where: x.id == ^c.there.id), set: [last_seen_at: now()])
      :ok = Follow.look()
      :ok = Follow.look()
      Process.sleep(50)
      assert Core.get_tenant(id)
      Repo.update_all(Telephony.Cdr, set: [inserted_at: ago(31)])

      # Nor while the new one could not fetch it.
      Repo.update_all(Move, set: [late_until: ago(40)])
      :ok = Follow.look()
      Process.sleep(50)
      assert Core.get_tenant(id)
      assert {:ok, %{rows: %{"cdrs" => []}}} = late.(DateTime.to_iso8601(ago(30)))
      :ok = Follow.look()
      wait_until(fn -> Core.get_tenant(id) == nil end)

      wait_until(fn ->
        Enum.all?(files, fn {k, _} -> QPBX.Storage.get(k) == {:error, :enoent} end)
      end)

      for t <- QPBX.Moves.Tables.copied(), t.name != "tenants" do
        left =
          Repo.query!("SELECT count(*) FROM #{t.name} WHERE tenant_id = $1", [Ecto.UUID.dump!(id)])

        assert {t.name, left.rows} == {t.name, [[0]]}
      end

      # Cut off before its last file, it is not removed yet.
      {:ok, key} = QPBX.Storage.put("recordings", "left")
      :ok = Arrival.note_removal(Repo.get!(Move, move), [key])
      assert %{removed: false} = Check.left(Repo.get!(Move, move))
      :ok = Switch.leave([Repo.get!(Move, move)])
      wait_until(fn -> QPBX.Storage.get(key) == {:error, :enoent} end)
      wait_until(fn -> Check.left(Repo.get!(Move, move)).removed end)

      # No number is left over for others here, and what was done stays in the log.
      assert Repo.aggregate(from(d in Core.Did, where: is_nil(d.tenant_id)), :count) == 0
      assert Repo.get_by(Core.AuditLog, action: "move.removed", tenant_label: full.name)
      :ok = Follow.look()
      assert %{removed_at: %DateTime{}} = row(move)
    end

    test "that has it back does not take an old answer of the directory for a new one", c do
      out = %{role: "out", state: "moved", peer: "there", remove: true}
      came = %{role: "in", state: "moved", peer: "there", arrived_at: now()}

      for {fields, at} <- [{out, ago(60)}, {came, now()}],
          do:
            Repo.insert!(
              struct!(
                Move,
                Map.merge(fields, %{
                  id: Ecto.UUID.generate(),
                  organization_id: c.tenant.id,
                  inserted_at: at
                })
              )
            )

      :ok = Switch.leave(Repo.all(from m in Move, where: m.role == "out" and m.state == "moved"))
      assert %{moved_to: nil, moving_at: nil} = Core.get_tenant(c.tenant.id)
    end

    test "cancelled during the pause, it goes on", c do
      :ok = Follow.look()
      assert Core.suspended?(Core.get_tenant!(c.tenant.id))
      {:ok, _} = Directory.cancel_move(c.id, @actor)
      :ok = Follow.look()
      refute Core.suspended?(Core.get_tenant!(c.tenant.id))
    end
  end

  test "nothing of a paused company is placed or sent on its own; in the new cell it is taken up" do
    tenant = FullCompany.make()
    id = tenant.id
    past = DateTime.add(now(), -60)

    [fax, hook, crm] =
      for {table, fields} <- [
            {"faxes", [direction: "out", status: "queued"]},
            {"webhook_deliveries", [status: "pending"]},
            {"crm_calls", [status: "pending"]},
            {"wakeup_calls", [next_at: past, calling_at: nil]},
            {"reach_calls", [due_at: past, status: "waiting"]},
            {"queue_calls", [callback_status: "waiting", callback_next_at: past]}
          ],
          mine = from(r in table, where: r.tenant_id == type(^id, :binary_id)),
          {1, [row]} <- [Repo.update_all(select(mine, [r], type(r.id, :binary_id)), set: fields)] do
        row
      end
      |> Enum.take(3)

    due = fn ->
      now = now()
      waiting = Telephony.Wakeups.due(now) ++ Telephony.Callbacks.due(now)

      Enum.count(waiting, &(&1.tenant_id == id)) +
        Enum.count(QPBX.Reach.due_tenants(now), &(&1 == id))
    end

    jobs = [
      {Telephony.FaxSend, %{"fax_id" => fax}},
      {QPBX.Integrations.Webhooks.Worker, %{"delivery_id" => hook}},
      {QPBX.Integrations.Crm.Worker, %{"call_id" => crm}}
    ]

    assert due.() == 3
    :ok = Core.hold_tenant(id)
    assert due.() == 0

    for {worker, args} <- jobs do
      job = %Oban.Job{args: args, attempt: 1, max_attempts: 3}
      assert worker.perform(job) == {:snooze, 60}
    end

    :ok = Core.resume_tenant_here(id)
    assert due.() == 3
    :ok = Telephony.take_up_faxes(id)
    :ok = QPBX.Integrations.take_up(id)

    for {worker, args} <- jobs,
        do: assert(Repo.get_by(Oban.Job, worker: inspect(worker), args: args, state: "available"))
  end

  describe "the new cell" do
    setup %{there: there} do
      tenant = FullCompany.make()
      copy = OldCell.copy(tenant.id)
      OldCell.leave(tenant, copy)
      {url, agent} = OldCell.start(copy)
      there |> Ecto.Changeset.change(address: url) |> Repo.update!()
      # Made here, its names are here.
      Repo.update_all(from(e in Entry, where: e.organization_id == ^tenant.id),
        set: [cell_id: there.id]
      )

      {:ok, %{id: id}} = Directory.start_move(tenant.id, "here", @actor)

      %{tenant: tenant, copy: copy, agent: agent, id: id}
    end

    # As `Follow` would, one after another.
    defp look do
      {:ok, moves} =
        Directory.ask_moves(
          for m <- Repo.all(Move),
              do: %{
                id: m.id,
                ready: m.ready_try,
                arrived: m.arrived_at != nil,
                prepared_at: m.prepared_at,
                trunks: [],
                stands: []
              }
        )

      :ok = Follow.take(moves)
      Repo.one!(Move)
    end

    # Not over HTTPS: the tests have one database connection, and the transaction waits for the answer.
    defp enter(move, c),
      do: Switch.enter(move, fn -> Directory.move_over(c.here, c.id, move.try) end)

    defp held(c) do
      assert :ok = Prepare.step(look())
      look()
      says(c.there, c.id, %{"trunks" => []})
      {:ok, _} = Directory.switch_move(c.id, %{}, @actor)
      assert %{state: "moving", hold: false} = move = look()
      assert :ok = Prepare.step(move)
      look()
      says(c.there, c.id, %{"trunks" => [], "ready" => 1})
      assert %{hold: true} = look()
    end

    test "has it, with its names, once the last changes came", c do
      move = held(c)
      # Changed until the pause.
      [%{"row" => row} = line] = c.copy.rows["tenants"]

      paused =
        row
        |> Jason.decode!()
        |> Map.merge(%{"moving_at" => "2026-12-31T10:00:00", "name" => "Last name"})

      [[text]] = Repo.query!("SELECT $1::text::jsonb::text", [Jason.encode!(paused)]).rows
      Agent.update(c.agent, &put_in(&1.rows["tenants"], [%{line | "row" => text}]))

      assert :ok = enter(move, c)

      assert %{name: "Last name", moving_at: nil, moved_to: nil} =
               here = Core.get_tenant!(c.tenant.id)

      refute Core.suspended?(%{here | suspended_at: nil})
      assert cell_of(c.tenant.id) == [c.here.id]
      assert %{state: "moved"} = row(c.id)

      # Its files are its own: no move removes them.
      assert %{arrived_at: %DateTime{}, state: "moved"} = look()
      assert %{arrived_at: %DateTime{}} = row(c.id)
      assert Repo.query!("SELECT count(*) FROM move_files").rows == [[0]]
      assert Prepare.step(look()) == :ok
      :ok = Follow.take([])
      :ok = Arrival.drop(Repo.one!(Move))
      assert Repo.all(Move) == []
      for {key, plain} <- c.copy.files, do: assert(QPBX.Storage.get(key) == {:ok, plain})
    end

    test "has what the old one recorded later, each once", c do
      [late] = for %{"row" => r} <- Enum.take(c.copy.rows["cdrs"], 1), do: Jason.decode!(r)
      [text] = for r <- Enum.take(c.copy.rows["recordings"], 1), do: r["row"]

      line = fn row ->
        [[text]] = Repo.query!("SELECT $1::text::jsonb::text", [Jason.encode!(row)]).rows
        %{"row" => text, "secrets" => %{}}
      end

      assert :ok = enter(held(c), c)
      assert %{arrived_at: %DateTime{}} = move = look()

      new = %{
        late
        | "id" => Ecto.UUID.generate(),
          "leg_uuid" => Ecto.UUID.generate(),
          "recording_key" => "recordings/2027/01/" <> Ecto.UUID.generate()
      }

      strange = %{new | "id" => Ecto.UUID.generate(), "tenant_id" => Ecto.UUID.generate()}

      came = fn ->
        Repo.aggregate(from(x in Telephony.Cdr, where: x.tenant_id == ^c.tenant.id), :count)
      end

      before = came.()

      # Another company's: none of them is taken.
      Agent.update(c.agent, &Map.put(&1, :late, %{"cdrs" => [line.(strange)]}))
      assert {:error, "the other cell sent rows" <> _} = Prepare.step(move)

      # With one that came with the last copy, and cut off before its file.
      rows = %{
        "cdrs" => [line.(late), line.(new)],
        "recordings" => [%{"row" => text, "secrets" => %{}}]
      }

      Agent.update(c.agent, fn s ->
        s
        |> Map.put(:late, rows)
        |> put_in([:files, new["recording_key"]], "sound")
        |> Map.put(:left, %{"files" => 0})
      end)

      assert {:error, _} = Prepare.step(move)
      assert came.() == before
      Agent.update(c.agent, &%{&1 | left: %{}})
      assert :ok = Prepare.step(move)
      assert came.() == before + 1
      assert QPBX.Storage.get(new["recording_key"]) == {:ok, "sound"}
      assert %{late_until: ~U[2027-01-01 10:00:00Z], error: nil} = move = Repo.reload!(move)
      assert Repo.query!("SELECT count(*) FROM move_files").rows == [[0]]

      # The next question is for later ones.
      Agent.update(c.agent, &Map.put(&1, :late, %{}))
      assert :ok = Prepare.step(move)
      assert_received {:asked, "late", %{"since" => "2027-01-01T10:00:00Z"}}
    end

    test "has a message that was still being stored, and lets the old cell go once it is deleted here",
         c do
      [%{"row" => message}] = c.copy.rows["voicemails"]
      assert :ok = enter(held(c), c)
      move = look()
      assert length(Core.tenant_name_digests(c.tenant.id)) >= 5

      line = fn changes ->
        row = message |> Jason.decode!() |> Map.merge(changes)
        [[text]] = Repo.query!("SELECT $1::text::jsonb::text", [Jason.encode!(row)]).rows
        %{"row" => text, "secrets" => %{}}
      end

      new = %{
        "id" => Ecto.UUID.generate(),
        "file_key" => "voicemail/2027/01/" <> Ecto.UUID.generate()
      }

      # Its mailbox is not here any more.
      orphan =
        %{new | "id" => Ecto.UUID.generate()} |> Map.put("mailbox_id", Ecto.UUID.generate())

      Agent.update(c.agent, fn s ->
        s
        |> Map.put(:late, %{"voicemails" => [line.(new), line.(orphan)]})
        |> put_in([:files, new["file_key"]], "hello")
      end)

      count = fn ->
        Repo.query!("SELECT count(*) FROM voicemails WHERE tenant_id = $1", [
          Ecto.UUID.dump!(c.tenant.id)
        ]).rows
      end

      # Nor what a form here would not take.
      sends = fn lines -> Agent.update(c.agent, &put_in(&1, [:late, "voicemails"], lines)) end
      sends.([line.(Map.put(new, "format", "${system}"))])

      assert {:error, "late records: not accepted, voicemails.format"} = Prepare.step(move)
      assert count.() == [[1]]
      sends.([line.(new), line.(orphan)])

      assert :ok = Prepare.step(move)
      assert count.() == [[2]]
      assert QPBX.Storage.get(new["file_key"]) == {:ok, "hello"}

      OldCell.leave(c.tenant, %{files: %{}})
      Repo.update_all(Move, set: [late_until: nil])
      assert :ok = Prepare.step(Repo.reload!(move))
      assert %{late_until: %DateTime{}, error: nil} = Repo.reload!(move)
      assert count.() == [[0]]

      # Also what a fetch that was cut off had kept aside.
      Repo.query!(
        "INSERT INTO move_rows (move_id, table_name, bucket, row, more) VALUES ($1, 'voicemails', 'abc', $2, '{}')",
        [Ecto.UUID.dump!(move.id), Jason.decode!(line.(new)["row"])]
      )

      Repo.update_all(Move, set: [late_until: nil])
      assert :ok = Prepare.step(Repo.reload!(move))
      assert %{late_until: %DateTime{}, error: nil} = Repo.reload!(move)
    end

    test "goes on with it after it forgot the move, having joined again", c do
      assert :ok = enter(held(c), c)
      Repo.delete_all(Move)
      assert %{state: "moved", arrived_at: nil} = move = look()
      assert :ok = Prepare.step(move)
      assert %{arrived_at: %DateTime{}, error: nil} = Repo.reload!(move)
      assert Core.get_tenant(c.tenant.id)
    end

    test "does not fetch it again while its old copy here is being removed", c do
      move = look()

      old =
        Repo.insert!(%Move{
          id: Ecto.UUID.generate(),
          organization_id: c.tenant.id,
          role: "gone",
          peer: "there"
        })

      {:ok, key} = QPBX.Storage.put("recordings", "old")
      :ok = Arrival.note_removal(old, [key])
      assert {:error, "its old copy" <> _} = Prepare.step(move)
      assert :ok = Arrival.drop(old)
      assert :ok = Prepare.step(move)
    end

    test "says how its address, certificate and phones are", c do
      dir = Path.join(System.tmp_dir!(), "certs#{System.unique_integer([:positive])}")
      before = Application.get_env(:qpbx, QPBX.Web.Health, [])
      config = Keyword.put(before, :certificate, mode: "per_host", tenants_dir: dir)
      Application.put_env(:qpbx, QPBX.Web.Health, config)
      on_exit(fn -> Application.put_env(:qpbx, QPBX.Web.Health, before) end)

      # Nothing of it is here: nothing to say.
      move = look()
      assert %{certificate: nil, dns: []} = Check.coming(move)
      assert QPBX.Moves.coming_domains() == %{}

      assert :ok = Prepare.step(move)
      domain = c.tenant.sip_domain
      assert %{^domain => "127.0.0.1"} = QPBX.Moves.coming_domains()

      assert %{certificate: "pending", stands: stands, dns: [%{name: ^domain} | _]} =
               Check.coming(move)

      assert "certificate" in stands
      File.mkdir_p!(Path.join(dir, domain))
      File.write!(Path.join([dir, domain, "failed"]), "refused")
      assert %{certificate: "failed: refused"} = Check.coming(move)
      File.write!(Path.join([dir, domain, "fullchain.pem"]), "x")
      assert %{certificate: "issued", stands: stands} = Check.coming(move)
      refute "certificate" in stands
      refute is_map_key(Check.coming(move, false), :dns)

      assert :ok = enter(held(c), c)
      assert %{phones: %{online: 0, away: [_ | _]}} = Check.coming(look())
      assert %{^domain => "127.0.0.1"} = QPBX.Moves.coming_domains()
    end

    test "does not have it when the directory says no, and then nothing changed", c do
      move = held(c)
      back(c.id, held_at: ago(11))
      assert {:error, "the try was over"} = enter(move, c)
      assert Core.get_tenant(c.tenant.id) == nil
      assert cell_of(c.tenant.id) == [c.there.id]
      assert %{state: "preparing"} = look()
      assert %{state: "preparing", problem: "the pause" <> _} = row(c.id)
    end

    test "has it later when it is switched but the answer was lost", c do
      move = held(c)
      assert {:error, "closed"} = Switch.enter(move, fn -> {:error, "closed"} end)
      assert Core.get_tenant(c.tenant.id) == nil
      # As the cell asks, over HTTPS; and once more.
      assert :ok = Directory.ask_switch(c.id, 1)
      assert :ok = Directory.ask_switch(c.id, 1)
      assert {:error, :refused} = Directory.ask_switch(c.id, 2)
      assert %{state: "moved"} = look()

      # Nothing more of the company is asked of the old cell.
      Agent.update(c.agent, &%{&1 | left: %{"buckets" => 0}})
      moved = Repo.one!(Move)
      # But by a cell that was restored from a backup of before: what it has may be less.
      assert {:error, "the other cell" <> _} = Prepare.step(%{moved | copied_try: nil})
      assert :ok = Prepare.step(moved)
      assert Core.get_tenant(c.tenant.id)
    end

    test "gives up what its database does not take", c do
      move = held(c)
      # A company of that name that the directory does not know of.
      Core.Tenant
      |> struct(Map.take(c.tenant, [:name, :slug, :timezone, :plan_id]))
      |> Map.put(:sip_domain, "other.example.test")
      |> Repo.insert!()

      assert {:error, "the new cell's database does not take it" <> _} = Prepare.step(move)
      assert %{state: "preparing", problem: "the new cell's" <> _} = row(c.id)
    end

    test "gives up when it goes on changing", c do
      move = held(c)
      # A cell whose digests are never what it sends.
      Agent.update(c.agent, &Map.put(&1, :other, "locations"))
      assert {:error, "it goes on changing" <> _} = Prepare.step(move)
      assert %{state: "moving"} = row(c.id)
      assert Core.get_tenant(c.tenant.id) == nil
    end
  end

  defp wait_until(fun, left \\ 100) do
    cond do
      fun.() -> :ok
      left == 0 -> flunk("not in time")
      true -> Process.sleep(10) && wait_until(fun, left - 1)
    end
  end
end
