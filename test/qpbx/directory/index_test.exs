defmodule QPBX.Directory.IndexTest do
  @moduledoc "The directory's index as cells reach it, and what they may do there."
  use QPBX.Web.ConnCase, async: false
  import Ecto.Query
  alias QPBX.Core
  alias QPBX.Core.AuditLog
  alias QPBX.Directory
  alias QPBX.Directory.{Cell, Entry, X509}
  alias QPBX.DirectoryNginx
  alias QPBX.Repo

  @actor {:system, "t"}

  setup do
    DirectoryNginx.setup_directory()
    {:ok, a: cell("cell-a"), b: cell("cell-b")}
  end

  defp cell(name, same? \\ false) do
    attrs = %{name: name, address: "https://#{name}.example.test"}
    {:ok, _, token} = Directory.invite_cell(attrs, @actor, same?)

    {:ok, certificate, _} = Directory.accept_cell(token, X509.request(X509.new_key()))
    DirectoryNginx.escaped(certificate)
  end

  defp ask(cell, action, body, status \\ 200) do
    build_conn()
    |> Plug.Test.put_peer_data(%{address: {127, 0, 0, 1}, port: 1, ssl_cert: nil})
    |> put_req_header("x-cell-certificate", cell)
    |> put_req_header("content-type", "application/json")
    |> post("/directory/index/" <> action, Jason.encode!(body))
    |> json_response(status)
  end

  defp entry(kind, value, organization \\ nil),
    do: %{kind: kind, value: value, organization: organization}

  defp reserve(cell, entries, ticket \\ 100),
    do: ask(cell, "reserve", %{entries: entries, ticket: ticket})["taken"]

  defp cell_of(kind, value) do
    with %{name: name} <- Directory.lookup(kind, value), do: name
  end

  test "a batch is reserved whole or not at all; the refusal names the value only", %{a: a, b: b} do
    org = Ecto.UUID.generate()
    assert reserve(a, [entry("slug", "acme", org), entry("number", "+442079460123")]) == []
    assert cell_of("slug", "ACME") == "cell-a"
    assert Repo.get_by(Entry, value: "acme").organization_id == org

    # Again, with one new name: which that is, is told, and the entry there keeps its organization.
    again = %{
      entries: [entry("slug", "Acme", Ecto.UUID.generate()), entry("slug", "more")],
      ticket: 50
    }

    assert ask(a, "reserve", again) ==
             %{"taken" => [], "new" => [%{"kind" => "slug", "value" => "more"}]}

    assert %{organization_id: ^org, ticket: 101} = Repo.get_by(Entry, value: "acme")

    # Only the whole list corrects it.
    moved = Ecto.UUID.generate()
    replace = %{entries: [entry("slug", "acme", moved)], ticket: 60, last: false}
    assert ask(a, "replace", replace) == %{"taken" => [], "full" => false}
    assert %{organization_id: ^moved, ticket: 101} = Repo.get_by(Entry, value: "acme")

    # The body's own idea of who asks counts for nothing.
    body = %{
      entries: [entry("slug", "other"), Map.put(entry("slug", "Acme"), :cell, "cell-a")],
      ticket: 200,
      cell: "cell-a",
      cell_id: Directory.lookup("slug", "acme").id
    }

    assert ask(b, "reserve", body) ==
             %{"taken" => [%{"kind" => "slug", "value" => "acme"}], "new" => []}

    assert cell_of("slug", "acme") == "cell-a"
    assert cell_of("slug", "other") == nil
  end

  test "a kind is a namespace of its own; an email is one cell's in both of its kinds",
       %{a: a, b: b} do
    assert reserve(a, [entry("slug", "x.example"), entry("user_email", "x@example.com")]) == []
    assert reserve(b, [entry("domain", "x.example")]) == []

    for kind <- ~w(user_email reseller_admin_email) do
      taken = [%{"kind" => kind, "value" => "x@example.com"}]
      assert reserve(b, [entry(kind, "X@Example.com")]) == taken
      page = %{entries: [entry(kind, "x@example.com")], ticket: 1, last: false}
      assert ask(b, "replace", page)["taken"] == taken
    end

    assert reserve(a, [entry("reseller_admin_email", "x@example.com")]) == []
    assert cell_of("reseller_admin_email", "x@example.com") == "cell-a"
  end

  defp limit(attrs), do: {:ok, _} = Core.update_platform_limits(attrs, @actor)
  defp slugs(range, name \\ "s"), do: for(n <- range, do: entry("slug", "#{name}#{n}"))

  @tag :capture_log
  test "a cell is told so often an hour that a name is taken, then nothing", %{a: a, b: b} do
    limit(%{directory_taken_per_hour: 100})
    assert reserve(a, slugs(1..200)) == []

    # A few lasting conflicts leave a cell all it needs, reserving and comparing alike.
    for _ <- 1..5, do: assert(length(reserve(b, slugs(1..10))) == 10)
    page = %{entries: slugs(1..50), ticket: 1, last: false}
    assert length(ask(b, "replace", page)["taken"]) == 50
    assert reserve(b, slugs(1..2, "free")) == []

    refused = %{"error" => "too_many_taken"}
    ask_for = &%{entries: [entry("slug", &1)], ticket: 1, last: true}
    assert ask(b, "reserve", ask_for.("s1"), 429) == refused
    # Neither would tell the free ones from the others, and nothing goes with a last page.
    assert ask(b, "reserve", ask_for.("free3"), 429) == refused
    assert ask(b, "replace", ask_for.("s1"), 429) == refused
    assert cell_of("slug", "free1") == "cell-b"
    assert cell_of("slug", "free3") == nil
    assert reserve(a, slugs(3..3, "free")) == []

    entries = from l in AuditLog, where: l.action == "directory.taken_limit"
    assert Repo.aggregate(entries, :count) == 1

    Repo.update_all(Cell, set: [taken_since: DateTime.add(DateTime.utc_now(:second), -3600)])
    assert [_] = reserve(b, slugs(1..1))
  end

  @tag :capture_log
  test "a cell holds so many names; what it gives up makes room", %{a: a} do
    limit(%{directory_names_per_cell: 1000})
    assert reserve(a, slugs(1..500)) == []
    assert reserve(a, slugs(501..999)) == []

    body = %{entries: slugs(999..1001), ticket: 100}
    assert ask(a, "reserve", body, 409) == %{"error" => "too_many_names"}
    assert cell_of("slug", "s1000") == nil
    # What it has already it may ask for again.
    assert reserve(a, slugs(1..500)) == []

    page = %{entries: slugs(1..1) ++ slugs(1000..1002), ticket: 200, last: true}
    assert ask(a, "replace", page) == %{"taken" => [], "full" => true}
    assert Repo.aggregate(Entry, :count) == 2
    assert ask(a, "replace", page) == %{"taken" => [], "full" => false}
    assert Repo.aggregate(Entry, :count) == 4
  end

  test "a cell releases its own only, and none it reserved again since", %{a: a, b: b} do
    assert reserve(a, [entry("mac", "0011223344aa")], 100) == []
    release = &ask(&1, "release", %{entries: [entry("mac", "0011223344aa")], ticket: &2})

    assert release.(b, 500) == %{}
    assert cell_of("mac", "0011223344aa") == "cell-a"

    # Deleted at 150, added again at 200, the release arriving last.
    assert reserve(a, [entry("mac", "0011223344aa")], 200) == []
    assert release.(a, 150) == %{}
    assert cell_of("mac", "0011223344aa") == "cell-a"

    assert release.(a, 300) == %{}
    assert cell_of("mac", "0011223344aa") == nil
    assert reserve(b, [entry("mac", "0011223344aa")]) == []
  end

  test "a cell's whole list, in pages", %{a: a, b: b} do
    reserve(a, [entry("slug", "gone"), entry("slug", "kept")], 100)
    reserve(a, [entry("slug", "being-written")], 1_000)
    reserve(b, [entry("slug", "theirs")], 100)

    page = &ask(a, "replace", %{entries: &1, ticket: 500, last: &2})["taken"]

    assert page.([entry("slug", "kept"), entry("slug", "theirs"), entry("slug", "new")], false) ==
             [%{"kind" => "slug", "value" => "theirs"}]

    # Nothing goes before the last page.
    assert cell_of("slug", "gone") == "cell-a"
    # The same phone's ports share a MAC.
    mac = entry("mac", "0011223344aa")
    assert page.([mac, mac], true) == []

    assert cell_of("slug", "gone") == nil
    for slug <- ~w(kept new being-written), do: assert(cell_of("slug", slug) == "cell-a")
    assert cell_of("mac", "0011223344aa") == "cell-a"
    assert cell_of("slug", "theirs") == "cell-b"
  end

  test "sizes, kinds and values are checked", %{a: a} do
    token = "qpbx_" <> String.duplicate("a", 43)

    for entries <- [
          nil,
          %{},
          [1],
          [%{kind: "slug"}],
          [entry("other", "x")],
          [entry("slug", "")],
          [entry("slug", 1)],
          [entry("slug", String.duplicate("a", 256))],
          [entry("slug", "a\0b")],
          [entry("slug", "a", "not an id")],
          [entry("slug", "a", %{})],
          [entry("api_key", token)],
          [entry("scim_token", "scim_x")],
          for(n <- 1..501, do: entry("slug", "s#{n}"))
        ],
        action <- ~w(reserve release replace),
        do: ask(a, action, %{entries: entries, ticket: 1, last: true}, 422)

    for ticket <- [nil, "1", -1, 1.5, 9_223_372_036_854_775_808],
        do: ask(a, "reserve", %{entries: [entry("slug", "x")], ticket: ticket}, 422)

    refute Repo.exists?(Entry)
  end

  test "without a cell's certificate nothing is answered", %{a: a} do
    {:ok, _} = Directory.remove_cell("cell-a", @actor)

    for action <- ~w(reserve release replace),
        certificate <- ["", a],
        do: ask(certificate, action, %{entries: [entry("slug", "x")], ticket: 1}, 401)
  end

  defp audited(action),
    do: Repo.all(from l in AuditLog, where: l.action == ^action, select: l.changes)

  test "a removed cell keeps its names, for itself once it joins again", %{a: a, b: b} do
    reserve(a, [entry("slug", "one"), entry("slug", "two")])
    {:ok, _} = Directory.remove_cell("cell-a", @actor)

    assert [%{"entries" => 2}] = audited("directory.cell_removed")
    assert cell_of("slug", "one") == nil
    assert [_] = reserve(b, [entry("slug", "one")])
    assert [%{entries: 2, removed_at: %DateTime{}}, %{entries: 0}] = Directory.list_cells()

    # Invited is not joined yet, and the invitation can be taken back.
    attrs = %{name: "cell-a", address: "https://new.example.test"}
    assert {:error, {:removed, 2}} = Directory.invite_cell(attrs, @actor)
    {:ok, _, unused} = Directory.invite_cell(attrs, @actor, true)
    assert cell_of("slug", "one") == nil
    {:ok, _} = Directory.remove_cell("cell-a", @actor)
    request = X509.request(X509.new_key())
    assert {:error, :invalid_token} = Directory.accept_cell(unused, request)

    a = cell("cell-a", true)
    assert cell_of("slug", "one") == "cell-a"
    assert [%{removed_at: nil, entries: 2}, _] = Directory.list_cells()
    assert reserve(a, [entry("slug", "one"), entry("slug", "four")]) == []
  end

  test "a removed cell's names are freed by a command of its own, audited", %{a: a, b: b} do
    reserve(a, [entry("slug", "one"), entry("slug", "two")])
    assert {:error, :not_removed} = Directory.release_cell("cell-a", @actor)
    assert {:error, :not_found} = Directory.release_cell("nobody", @actor)
    {:ok, _} = Directory.remove_cell("cell-a", @actor)
    assert {:ok, %{entries: 2}} = Directory.release_cell("cell-a", @actor)

    assert [%{"entries" => 2}] = audited("directory.cell_released")
    assert reserve(b, [entry("slug", "one")]) == []
    assert [%{name: "cell-b"}] = Directory.list_cells()
  end
end
