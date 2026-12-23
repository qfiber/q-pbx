defmodule QPBX.Migration.ThreeCXTest do
  @moduledoc """
  The 3CX import on the lab 3CX's own backup (`test/fixtures/migration/3cx-20.zip`, trimmed by
  `lab/tools/migration_fixtures.py`), as it is and with settings changed.
  """
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.{Core, Migration}

  @actor {:system, "test"}
  @fixture "test/fixtures/migration/3cx-20.zip"

  setup do
    t = tenant_fixture()
    p = %Core.Scope{kind: :platform}

    {:ok, trunk} =
      Core.create_trunk(
        p,
        %{name: "T", auth_mode: "ip", addresses: [%{host: "192.0.2.46"}]},
        @actor
      )

    for n <- ~w(+97235550100 +97235550101 +97235550102),
        do:
          {:ok, _} = Core.create_did(p, %{number: n, trunk_id: trunk.id, tenant_id: t.id}, @actor)

    %{scope: Core.scope_for(user_fixture(t, "tenant_admin"))}
  end

  # The fixture with texts of its settings replaced.
  defp changed(replacements) do
    {:ok, files} = :zip.extract(String.to_charlist(@fixture), [:memory])

    files =
      for {name, data} <- files do
        if name == ~c"1Db.xml",
          do:
            {name,
             Enum.reduce(replacements, data, fn {from, to}, xml ->
               assert xml =~ from
               String.replace(xml, from, to)
             end)},
          else: {name, data}
      end

    path = Path.join(System.tmp_dir!(), "3cx-#{System.unique_integer([:positive])}.zip")
    {:ok, _} = :zip.create(String.to_charlist(path), files)
    on_exit(fn -> File.rm(path) end)
    path
  end

  defp item(items, kind, name), do: Enum.find(items, &(&1.kind == kind and &1.name =~ name))
  defp by(list, key, value), do: Enum.find(list, &(Map.get(&1, key) == value))

  test "the sample company: all of it, then a second run changing nothing", %{scope: scope} do
    assert {:ok, %{items: dry}} = Migration.backup_dry_run(scope, @fixture)
    assert Core.list_extensions(scope) == []
    assert {:ok, %{items: items}} = Migration.backup_import(scope, @fixture, @actor)

    assert Enum.map(dry, &{&1.kind, &1.name, &1.status}) ==
             Enum.map(items, &{&1.kind, &1.name, &1.status})

    assert for(%{status: s} = i when s != :new <- items, do: i.kind) == [:trunk]
    assert item(items, :extension, "101").notes == ["voicemail", "greeting unavailable"]

    extensions = Core.list_extensions(scope)
    [x101, x102, x103, x104] = for n <- ~w(101 102 103 104), do: by(extensions, :number, n)
    assert x104.name == "נועה חשבונות"
    assert x102.forward_no_answer == "103"
    assert x103.forward_no_answer == "+972525550188" and x103.forward_busy == "+972500000103"
    assert x103.external_caller_id == "+97235550102"

    # The menu is closed on Sundays and Monday evenings; the braces desk has a break.
    [breaks, hours] = scope |> Core.list_time_conditions() |> Enum.sort_by(& &1.name)
    assert breaks.name == "Braces desk (803) breaks" and breaks.open_type == "queue"
    assert breaks.closed_type == "ring_group"
    assert [%{days: [2], from: "13:00", to: "14:00"}] = breaks.rules
    assert hours.name == "Main menu (802) hours" and hours.open_type == "ivr"
    assert hours.closed_type == "voicemail" and hours.closed_id == x101.id

    dids = Core.list_dids(scope)
    assert by(dids, :number, "+97235550100").destination_type == "ring_group"
    assert by(dids, :number, "+97235550101").destination_id == hours.id
    assert by(dids, :number, "+97235550102").destination_id == breaks.id

    # "9, then 9 or 10 digits": numbers at home, the 9 as the company's outside-line prefix.
    assert scope |> Core.list_dial_rules() |> Enum.map(& &1.pattern) |> Enum.sort() ==
             ["0XXXXXXXX", "0XXXXXXXXX"]

    assert Core.call_settings(scope).outside_prefix == "9"
    assert [%{name: "Maya Supplier"}] = Core.list_contacts(scope)

    assert {:ok, %{items: again}} = Migration.backup_import(scope, @fixture, @actor)
    # Numbers are pointed again on every run.
    assert again |> Enum.filter(&(&1.status == :new)) |> Enum.all?(&(&1.kind == :did))
  end

  test "holidays, breaks and hours in front of a menu, in that order", %{scope: scope} do
    {:ok, files} = :zip.extract(String.to_charlist(@fixture), [:memory])
    {_, xml} = List.keyfind(files, ~c"1Db.xml", 0)
    [_, menu] = Regex.run(~r{(<IVR>(?:(?!</IVR>).)*<Name>Main menu</Name>.*?</IVR>)}s, xml)

    full =
      menu
      |> String.replace(~r{<HolidaysRoute>.*?<}, "<HolidaysRoute>None..<")
      |> String.replace(~r{<BreakTimeRoute>.*?<}, "<BreakTimeRoute>External..0525550188<")
      |> String.replace(
        ~r{<BreakTimeRoutePromptEnabled>.*?<},
        "<BreakTimeRoutePromptEnabled>True<"
      )

    assert {:ok, %{items: items}} =
             Migration.threecx_import(scope, changed([{menu, full}]), @actor)

    tcs = Core.list_time_conditions(scope)

    [holidays, breaks, hours] =
      for k <- ~w(holidays breaks hours), do: by(tcs, :name, "Main menu (802) #{k}")

    assert holidays.use_holidays and holidays.closed_type == "hangup"
    assert holidays.open_id == breaks.id
    assert breaks.open_number == "+972525550188" and breaks.closed_id == hours.id
    assert hours.open_type == "ivr"
    assert by(Core.list_dids(scope), :number, "+97235550101").destination_id == holidays.id

    assert %{status: :partial, notes: [note]} =
             item(items, :time_condition, "802\\) breaks" |> Regex.compile!())

    assert note =~ "announcement"
  end

  test "what is switched off or has no equivalent is said, not dropped", %{scope: scope} do
    path =
      changed([
        {"<To>Extension</To>\n<Internal DN=\"103\" />", "<To>CallFlow</To>"},
        {"<Value>0525550199</Value>", "<Value>0525*</Value>"}
      ])

    assert {:ok, %{items: items}} = Migration.threecx_dry_run(scope, path)
    assert item(items, :extension, "102").notes |> Enum.any?(&(&1 =~ "CallFlow"))
    assert %{status: :skipped} = item(items, :blocked, "0525")
  end

  test "other versions, passwords and other files are refused by name", %{scope: scope} do
    assert {:error, {:threecx_version, "18.0.9.20"}} =
             Migration.backup_dry_run(scope, changed([{"20.0.10.1821", "18.0.9.20"}]))

    path = Path.join(System.tmp_dir!(), "3cx-#{System.unique_integer([:positive])}.zip")
    on_exit(fn -> File.rm(path) end)

    # Encrypted data is no valid deflate stream: scramble the settings' bytes in place.
    <<head::binary-60, body::binary-200, rest::binary>> = File.read!(@fixture)
    File.write!(path, [head, :crypto.exor(body, :binary.copy(<<0xA5>>, 200)), rest])
    assert {:error, :encrypted} = Migration.threecx_dry_run(scope, path)

    {:ok, _} = :zip.create(String.to_charlist(path), [{~c"notes.txt", "hello"}])
    assert {:error, :not_a_backup} = Migration.backup_dry_run(scope, path)

    assert {:error, :not_a_backup} =
             Migration.threecx_dry_run(scope, "test/fixtures/migration/freepbx-17.tar.gz")

    assert {:error, _} = Migration.freepbx_dry_run(scope, @fixture)
  end

  test "an XML entity is refused, never expanded" do
    xml = ~s(<!DOCTYPE a [<!ENTITY x "boom">]><a>&x;</a>)
    assert QPBX.Migration.ThreeCX.Xml.parse(xml) == {:error, :bad_xml}
  end
end
