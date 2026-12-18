defmodule QPBX.Migration.FixturesTest do
  @moduledoc """
  The importers on the lab test servers' own backups and exports (#74, `test/fixtures/migration/`,
  trimmed by `lab/tools/migration_fixtures.py`): FreePBX 17 and 16, two FusionPBX domains. What
  each report says, by kind and outcome, and a second run changing nothing.
  """
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.{Core, Migration}

  @actor {:system, "test"}
  @dir "test/fixtures/migration"

  # The sample company on each FreePBX: the same, except FreePBX 16's chan_sip extension.
  @freepbx %{
    announcement: [new: 2],
    blocked: [new: 2],
    conference: [partial: 1],
    contact: [new: 2],
    did: [skipped: 5],
    holiday: [new: 4],
    ivr: [new: 2],
    other: [skipped: 1],
    paging: [new: 1],
    parking: [new: 1],
    prompt: [new: 4, partial: 2],
    queue: [partial: 1],
    ring_group: [new: 4],
    route: [new: 1, skipped: 1],
    time_condition: [new: 3],
    trunk: [skipped: 1]
  }

  setup do
    t = tenant_fixture()
    %{scope: Core.scope_for(user_fixture(t, "tenant_admin"))}
  end

  defp summary(items) do
    items
    |> Enum.group_by(& &1.kind, & &1.status)
    |> Map.new(fn {kind, s} -> {kind, s |> Enum.frequencies() |> Enum.sort()} end)
  end

  defp names(items, kind), do: for(%{kind: ^kind, name: n} <- items, do: n)

  for {file, extensions} <- [{"freepbx-17", 8}, {"freepbx-16", 9}] do
    test "#{file}: what the sample company becomes; a second run changes nothing", %{scope: scope} do
      path = Path.join(@dir, unquote(file) <> ".tar.gz")
      assert {:ok, %{items: dry}} = Migration.freepbx_dry_run(scope, path)
      assert {:ok, %{items: items}} = Migration.freepbx_import(scope, path, @actor)
      assert summary(dry) == summary(items)
      assert summary(items) == Map.put(@freepbx, :extension, new: unquote(extensions))
      assert "108 Lobby / לובי / الردهة" in names(items, :extension)
      assert names(items, :ivr) |> Enum.sort() == ["Billing menu", "Main menu"]
      assert length(Core.list_extensions(scope)) == unquote(extensions)

      assert {:ok, %{items: again}} = Migration.freepbx_import(scope, path, @actor)
      refute Enum.any?(again, &(&1.status == :new))
    end
  end

  test "FreePBX 16's chan_sip extension comes over too", %{scope: scope} do
    {:ok, %{items: items}} =
      Migration.freepbx_dry_run(scope, Path.join(@dir, "freepbx-16.tar.gz"))

    assert "109 Old desk (chan_sip)" in names(items, :extension)
  end

  test "FusionPBX's dental domain: phones, routing, queues, conferences, paging", %{scope: scope} do
    path = Path.join(@dir, "fusionpbx-dental.tar.gz")
    assert {:ok, %{items: items}} = Migration.fusionpbx_import(scope, path, @actor)

    assert summary(items) == %{
             blocked: [new: 2],
             conference: [partial: 1],
             contact: [new: 2],
             did: [skipped: 4],
             extension: [new: 8],
             holiday: [new: 4],
             ivr: [new: 2, partial: 2],
             paging: [new: 1],
             prompt: [new: 6, partial: 1],
             queue: [partial: 1],
             ring_group: [new: 4],
             route: [new: 1],
             time_condition: [new: 3]
           }

    assert Enum.any?(Core.list_extensions(scope), &(&1.number == "101"))
    # Its outbound route's ^(0\d{8,9})$ as the numbers it may call (#88).
    assert scope |> Core.list_dial_rules() |> Enum.map(& &1.pattern) |> Enum.sort() ==
             ["0XXXXXXXX", "0XXXXXXXXX"]

    assert {:ok, %{items: again}} = Migration.fusionpbx_import(scope, path, @actor)
    refute Enum.any?(again, &(&1.status == :new))
  end

  test "FusionPBX's law domain: a second, smaller company", %{scope: scope} do
    path = Path.join(@dir, "fusionpbx-law.tar.gz")
    assert {:ok, %{items: items}} = Migration.fusionpbx_import(scope, path, @actor)

    assert summary(items) == %{
             did: [skipped: 1],
             extension: [new: 3],
             ivr: [new: 1],
             prompt: [new: 1],
             ring_group: [new: 1]
           }
  end
end
