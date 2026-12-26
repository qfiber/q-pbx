defmodule QPBX.Directory.IndexTest do
  @moduledoc "The directory's index as cells reach it, and what they may do there."
  use QPBX.Web.ConnCase, async: false
  import Ecto.Query
  alias QPBX.Core.AuditLog
  alias QPBX.Directory
  alias QPBX.Directory.{Entry, X509}
  alias QPBX.DirectoryNginx
  alias QPBX.Repo

  @actor {:system, "t"}

  setup do
    DirectoryNginx.setup_directory()
    {:ok, a: cell("cell-a"), b: cell("cell-b")}
  end

  defp cell(name) do
    {:ok, _, token} =
      Directory.invite_cell(%{name: name, address: "https://#{name}.example.test"}, @actor)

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
    # Again, for the same organization.
    assert reserve(a, [entry("slug", "acme", org)]) == []

    # The body's own idea of who asks counts for nothing.
    body = %{
      entries: [entry("slug", "other"), Map.put(entry("slug", "Acme"), :cell, "cell-a")],
      ticket: 200,
      cell: "cell-a",
      cell_id: Directory.lookup("slug", "acme").id
    }

    assert ask(b, "reserve", body) == %{"taken" => [%{"kind" => "slug", "value" => "acme"}]}
    assert cell_of("slug", "acme") == "cell-a"
    assert cell_of("slug", "other") == nil
  end

  test "a kind is a namespace of its own", %{a: a, b: b} do
    assert reserve(a, [entry("user_email", "x@example.com")]) == []
    assert reserve(b, [entry("reseller_admin_email", "X@example.com")]) == []
    assert [%{"value" => "x@example.com"}] = reserve(b, [entry("user_email", "X@Example.com")])
    assert cell_of("reseller_admin_email", "x@example.com") == "cell-b"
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

  test "a removed cell's names go with it, audited", %{a: a, b: b} do
    reserve(a, [entry("slug", "one"), entry("slug", "two")])
    reserve(b, [entry("slug", "three")])
    {:ok, _} = Directory.remove_cell("cell-a", @actor)

    assert [%{value: "three"}] = Repo.all(Entry)
    removed = Repo.one(from l in AuditLog, where: l.action == "directory.cell_removed")
    assert removed.changes["entries"] == 2
    assert reserve(b, [entry("slug", "one")]) == []
  end
end
