defmodule QPBX.MovesTest do
  @moduledoc "The directory names a move, both cells hear of it, and the old one answers the new one only."
  use QPBX.DataCase, async: false

  alias QPBX.{Core, Directory, DirectoryNginx, FullCompany, Moves, OldCell}
  alias QPBX.Directory.{Cell, Entry}
  alias QPBX.Moves.{Company, Follow, Move}

  @moduletag :capture_log
  @actor {:system, "test"}

  # This installation is the directory and its cell `here`; `there` is only a row.
  setup do
    DirectoryNginx.setup_directory()
    DirectoryNginx.join()
    here = Repo.one!(Cell)

    {:ok, there, _} =
      Directory.invite_cell(%{name: "there", address: "https://there.example.test"}, @actor)

    there =
      there
      |> Ecto.Changeset.change(joined_at: DateTime.utc_now(:second), fingerprint: "ab")
      |> Repo.update!()

    %{here: here, there: there, url: Directory.membership().address}
  end

  defp named(cell, id \\ Ecto.UUID.generate()) do
    Repo.insert!(%Entry{
      kind: "slug",
      value: "c#{System.unique_integer([:positive])}",
      cell_id: cell.id,
      organization_id: id,
      ticket: 1
    })

    id
  end

  test "started, both cells hear of it; cancelled, each has nothing left", %{
    here: here,
    there: there
  } do
    leaving = named(here)
    coming = named(there)
    assert {:ok, out} = Directory.start_move(leaving, "there", @actor)

    assert {:error, :busy} = Directory.start_move(leaving, "there", @actor)
    assert {:error, :busy} = Directory.start_move(coming, "here", @actor)
    assert {:error, :same_cell} = Directory.start_move(leaving, "here", @actor)
    assert {:error, :not_found} = Directory.start_move(leaving, "nowhere", @actor)
    assert {:error, :not_found} = Directory.start_move(Ecto.UUID.generate(), "there", @actor)
    assert {:error, :not_found} = Directory.start_move("x", "there", @actor)

    :ok = Follow.look()

    assert [%{role: "out", organization_id: ^leaving, peer: "there", peer_certificate: "ab"}] =
             Repo.all(Move)

    # Joined anew, it has another certificate.
    there |> Ecto.Changeset.change(fingerprint: "cd") |> Repo.update!()
    :ok = Follow.look()
    assert [%{peer_certificate: "cd"}] = Repo.all(Move)

    assert {:ok, _} = Directory.cancel_move(out.id, @actor)
    assert {:error, :not_found} = Directory.cancel_move(out.id, @actor)
    :ok = Follow.look()
    assert Repo.all(Move) == []

    assert {:ok, move} = Directory.start_move(coming, "here", @actor)
    # Told to the directory: how far it is.
    :ok =
      Follow.take([
        %{
          "id" => move.id,
          "organization" => coming,
          "role" => "in",
          "peer" => "there",
          "address" => DirectoryNginx.closed()
        }
      ])

    Repo.update_all(Move,
      set: [rows_total: 7, rows_done: 3, error: "a\nb", prepared_at: DateTime.utc_now(:second)]
    )

    :ok = Follow.look()

    assert [
             %{said: %{"rows_total" => 7, "rows_done" => 3, "error" => "a b"}},
             %{state: "cancelled"}
           ] = Enum.sort_by(Directory.list_moves(), & &1.state, :desc)

    assert {:ok, _} = Directory.remove_cell("there", @actor)
    assert Enum.map(Directory.list_moves(), & &1.state) == ~w(cancelled cancelled)
    :ok = Follow.look()
    assert Repo.all(Move) == []

    actions =
      Repo.all(
        from a in Core.AuditLog,
          where: like(a.action, "%move%") and a.action != "directory.cell_removed",
          select: a.action
      )

    assert Enum.frequencies(actions) == %{
             "directory.move_started" => 2,
             "directory.move_cancelled" => 1,
             "move.started" => 2,
             "move.ended" => 2
           }
  end

  test "a directory that does not answer ends nothing; leaving it does", %{here: here} do
    {:ok, _} = here |> named() |> Directory.start_move("there", @actor)
    :ok = Follow.look()
    Repo.update_all(Directory.Membership, set: [address: DirectoryNginx.closed()])
    :ok = Follow.look()
    assert [%{role: "out"}] = Repo.all(Move)

    DirectoryNginx.cell()
    {:ok, _} = Directory.leave(@actor)
    :ok = Follow.look()
    assert Repo.all(Move) == []
  end

  test "a cell's nonsense about its moves is refused or cut", %{here: here, there: there} do
    {:ok, move} = there |> named() |> Directory.start_move("here", @actor)
    assert {:error, :invalid_request} = Directory.moves_of(here, "x")

    said = %{
      "id" => move.id,
      "rows_total" => -1,
      "rows_done" => "7",
      "files_done" => 2,
      "error" => %{},
      "x" => 1
    }

    assert {:ok, %{moves: [%{role: "in"}]}} = Directory.moves_of(here, [said, 1, %{"id" => "x"}])

    assert [%{said: %{"files_done" => 2, "error" => nil, "prepared_at" => nil} = kept}] =
             Directory.list_moves()

    assert %{"stands" => [], "trunks" => nil} = kept
    assert map_size(kept) == 8

    # The old cell has no say in how far the new one is.
    assert {:ok, %{moves: [%{role: "out", certificate: _}]}} =
             Directory.moves_of(there, [%{said | "files_done" => 9}])

    assert [%{said: ^kept}] = Directory.list_moves()
  end

  describe "the old cell answers" do
    setup %{here: here} do
      tenant = FullCompany.make()

      move =
        Repo.insert!(%Move{
          id: Ecto.UUID.generate(),
          organization_id: tenant.id,
          role: "out",
          peer: "here",
          peer_certificate: here.fingerprint
        })

      %{tenant: tenant, move: move}
    end

    defp ask(c, question, params) do
      params = Map.merge(%{move: c.move.id, shape: Company.shape()}, params)
      Directory.ask_other_cell(c.url, "/move/" <> question, params, max_body: 10_000_000)
    end

    test "what was asked, of this company only", c do
      other = FullCompany.make()
      copy = OldCell.copy(c.tenant.id)
      buckets = OldCell.buckets(copy.rows["users"])
      assert {:ok, %{"buckets" => %{"users" => ^buckets} = all}} = ask(c, "buckets", %{})
      refute is_map_key(all, "platform_admins")

      assert {:ok, %{"rows" => rows}} =
               ask(c, "rows", %{table: "users", buckets: Map.keys(buckets)})

      assert Enum.sort(rows) == Enum.sort(copy.rows["users"])
      assert {:ok, %{"rows" => []}} = ask(c, "rows", %{table: "users", buckets: []})

      [theirs | _] = Map.keys(OldCell.copy(other.id).files)
      [own | _] = Map.keys(copy.files)

      assert {:ok, %{"files" => files, "missing" => [^theirs]}} =
               ask(c, "files", %{keys: [own, theirs]})

      assert files == %{own => Base.encode64(copy.files[own])}

      for {question, params} <- [
            {"rows", %{table: "platform_admins", buckets: []}},
            {"rows", %{table: 1, buckets: []}},
            {"rows", %{table: "users", buckets: "x"}},
            {"rows", %{table: "users", buckets: [1]}},
            {"files", %{keys: [%{}]}},
            {"drop", %{}}
          ],
          do: assert({:error, {422, "invalid_request"}} = ask(c, question, params))

      assert {:error, {409, "other_release"}} = ask(c, "buckets", %{shape: "x"})
    end

    test "nginx passes the other cell's certificate on for every question" do
      conf = File.read!("ansible/roles/nginx/templates/nginx.conf.j2")
      assert conf =~ "/move/(buckets|rows|files|late)$"
    end

    test "an answer in many pieces", c do
      plain = :crypto.strong_rand_bytes(3_000_000)
      {:ok, key} = QPBX.Storage.put("recordings", plain)

      Repo.update_all(
        from(r in "recordings", where: r.tenant_id == ^Ecto.UUID.dump!(c.tenant.id)),
        set: [file_key: key]
      )

      assert {:ok, %{"files" => %{^key => data}}} = ask(c, "files", %{keys: [key]})
      assert Base.decode64!(data) == plain
    end

    test "nobody else", c do
      for move <- [Ecto.UUID.generate(), "x", nil, %{}],
          do: assert({:error, {404, _}} = ask(c, "buckets", %{move: move}))

      body = %{move: c.move.id, shape: Company.shape(), table: "users"}
      assert {:error, {404, _}} = Directory.Client.post(c.url, "/move/buckets", body, [])

      # Another cell of the same directory.
      Repo.update_all(Move, set: [peer_certificate: "ab"])
      assert {:error, {404, _}} = ask(c, "buckets", %{})
      Repo.update_all(Move, set: [peer_certificate: nil])
      assert {:error, {404, _}} = ask(c, "buckets", %{})

      # Over, or this is the cell it goes to.
      for role <- ~w(gone in) do
        Repo.update_all(Move, set: [peer_certificate: c.here.fingerprint, role: role])
        assert {:error, {404, _}} = ask(c, "buckets", %{})
      end

      assert Moves.answer("", "buckets", %{"move" => c.move.id}) == {:error, :not_found}
    end
  end
end
