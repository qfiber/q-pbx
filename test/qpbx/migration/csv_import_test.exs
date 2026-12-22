defmodule QPBX.Migration.CSVImportTest do
  @moduledoc "Extensions and numbers from CSV: the template, the dry run, the import, a second run, rows refused."
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.{Core, Migration, Telephony}

  @actor {:system, "test"}
  @p %Core.Scope{kind: :platform}

  setup do
    t = tenant_fixture()
    scope = Core.scope_for(user_fixture(t, "tenant_admin"))
    {:ok, box} = Core.create_fax_box(scope, %{name: "Office fax"}, @actor)
    %{t: t, scope: scope, box: box}
  end

  defp item(items, name), do: Enum.find(items, &String.starts_with?(&1.name, name))

  describe "extensions" do
    test "the template imports as it is", %{scope: scope} do
      template = Migration.csv_template(:extensions, scope)
      assert {:ok, %{items: items}} = Migration.csv_import(:extensions, scope, template, @actor)
      assert Enum.map(items, & &1.status) == [:new, :new]

      [e101, e102] = Core.list_extensions(scope)
      assert e101.external_caller_id == "+442079460123"
      assert e102.forward_busy == "101"
      assert e102.no_answer_seconds == 30
      assert e102.follow_me_numbers == ["+447700900123"] and e102.follow_me_enabled
      assert [%{mac: mac}] = e102.devices
      assert mac =~ ~r/00:?0B:?82/i
      assert Telephony.mailbox(scope, e101.id).email == "reception@example.com"
      assert is_nil(Telephony.mailbox(scope, e102.id).id)
    end

    test "a dry run writes nothing; the import does; a second run leaves them", %{
      scope: scope,
      box: box
    } do
      csv = """
      number,name,sip_password,voicemail,voicemail_pin,call_type,fax_box,dnd
      201,Ann,Str0ng-pass-201,yes,739154,audio,,no
      202,Fax line,,no,,fax,office fax,
      203,Bob,,yes,,,,yes
      """

      assert {:ok, %{items: dry}} = Migration.csv_dry_run(:extensions, scope, csv)
      assert Enum.map(dry, & &1.status) == [:new, :new, :new]

      assert item(dry, "203").notes == [
               "a SIP password is made up",
               "voicemail",
               "a voicemail PIN is made up"
             ]

      assert Core.list_extensions(scope) == []

      assert {:ok, %{items: done}} = Migration.csv_import(:extensions, scope, csv, @actor)
      assert item(done, "201").notes == ["voicemail"]

      assert ["SIP login 203, new password: " <> _, "voicemail", "voicemail PIN made up: " <> _] =
               item(done, "203").notes

      exts = Map.new(Core.list_extensions(scope), &{&1.number, &1})
      assert exts["202"].call_type == "fax" and exts["202"].fax_box_id == box.id
      assert exts["203"].dnd
      assert hd(exts["201"].devices).sip_credential.username == "201"

      assert {:ok, %{items: again}} = Migration.csv_import(:extensions, scope, csv, @actor)
      assert Enum.map(again, & &1.status) == [:exists, :exists, :exists]
    end

    test "rows with values that do not fit are refused with the line and the reason", %{
      scope: scope
    } do
      csv = """
      number,name,caller_id,dnd,ring_seconds,voicemail,voicemail_pin,call_type,fax_box,colour
      301,A,not a number,,,,,,,red
      302,B,,maybe,,,,,,
      303,C,,,3,,,,,
      304,D,,,,yes,12,,,
      305,E,,,,,,fax,,
      306,F,,,,,,,No such box,
      301,A again,,,,,,,,
      07,Short,,,,,,,,
      308,,,,,,,,,
      """

      {:ok, %{items: [file | rows]}} = Migration.csv_import(:extensions, scope, csv, @actor)
      assert file.kind == :file and hd(file.notes) =~ "columns not used: colour"
      assert Enum.reject(rows, &(&1.status == :skipped)) == []

      notes = Map.new(rows, &{&1.name, Enum.join(&1.notes, " ")})
      assert notes["301 A"] =~ "line 2: caller_id"
      assert notes["302 B"] =~ "line 3: dnd"
      assert notes["303 C"] =~ "no_answer_seconds"
      assert notes["304 D"] =~ "voicemail_pin: 4 to 10 digits"
      assert notes["305 E"] =~ "fax box"
      assert notes["306 F"] =~ "fax_box"
      assert notes["301 A again"] =~ "line 8: number also on line 2"
      assert notes["07 Short"] =~ "number"
      assert notes["308"] =~ "name"
      assert Core.list_extensions(scope) == []
    end

    test "a file without a number column, or that is not text", %{scope: scope} do
      assert Migration.csv_dry_run(:extensions, scope, "name\nAnn\n") ==
               {:error, :missing_number_column}

      assert Migration.csv_dry_run(:extensions, scope, <<0xFF, 0xFE, 0>>) == {:error, :not_utf8}
    end
  end

  describe "numbers" do
    setup %{t: t, scope: scope} do
      {:ok, trunk} =
        Core.create_trunk(
          @p,
          %{name: "Carrier-A", auth_mode: "ip", addresses: [%{host: "192.0.2.44"}]},
          @actor
        )

      {:ok, _} = Core.create_extension(scope, %{number: "101", name: "Ann"}, @actor)
      {:ok, _} = Core.create_ring_group(scope, %{name: "Sales", number: "600"}, @actor)
      other = tenant_fixture()
      %{trunk: trunk, other: other, slug: t.slug}
    end

    test "the platform adds numbers to a trunk and a company and points them", %{
      scope: scope,
      slug: slug,
      other: other,
      trunk: trunk
    } do
      {:ok, _} =
        Core.create_did(
          @p,
          %{number: "+97239990009", trunk_id: trunk.id, tenant_id: other.id},
          @actor
        )

      csv = """
      number,trunk,company,destination_type,destination
      039990001,carrier-a,#{slug},extension,101
      +97239990002,Carrier-A,#{String.upcase(slug)},ring_group,sales
      039990003,carrier-a,#{slug},,
      039990004,carrier-a,,,
      039990005,nope,#{slug},,
      039990006,carrier-a,nobody,,
      039990007,carrier-a,#{slug},ivr,Main
      039990009,carrier-a,#{slug},,
      039990001,carrier-a,#{slug},,
      """

      assert {:ok, %{items: dry}} = Migration.csv_dry_run(:numbers, @p, csv)

      assert Enum.map(dry, & &1.status) ==
               [:new, :new, :new, :new, :skipped, :skipped, :skipped, :skipped, :skipped]

      assert Core.list_dids(scope) == []

      assert {:ok, %{items: done}} = Migration.csv_import(:numbers, @p, csv, @actor)
      assert Enum.map(done, & &1.status) == Enum.map(dry, & &1.status)
      assert Enum.at(done, 0).notes == ["to extension 101"]
      assert Enum.at(done, 4).notes == [~s(line 6: trunk: "nope" is not a trunk)]
      assert Enum.at(done, 6).notes == [~s(line 8: destination: no ivr "Main" in this company)]
      assert hd(Enum.at(done, 7).notes) =~ "another company"
      assert Enum.at(done, 8).notes == ["line 10: number also on line 2"]

      mine = Map.new(Core.list_dids(scope), &{&1.number, &1})
      assert mine["+97239990001"].destination_type == "extension"
      assert mine["+97239990002"].destination_type == "ring_group"
      assert is_nil(mine["+97239990003"].destination_type)
      assert Enum.find(Core.list_dids(@p), &(&1.number == "+97239990004")).tenant_id == nil

      # Again: the company's numbers are here; a destination given is set, none given left.
      again = """
      number,trunk,company,destination_type,destination
      039990003,carrier-a,#{slug},external,0501234567
      039990001,carrier-a,#{slug},,
      """

      assert {:ok, %{items: [a, b]}} = Migration.csv_import(:numbers, @p, again, @actor)
      assert {a.status, b.status} == {:exists, :exists}
      assert b.notes == ["no destination given"]
      mine = Map.new(Core.list_dids(scope), &{&1.number, &1})
      assert mine["+97239990003"].destination_number == "+972501234567"
      assert mine["+97239990001"].destination_type == "extension"
    end

    test "a company points its own numbers", %{scope: scope, trunk: trunk, t: t, other: other} do
      for {n, tid} <- [
            {"+97239990001", t.id},
            {"+97239990002", t.id},
            {"+97239990003", other.id},
            {"+97239990004", t.id}
          ],
          do:
            {:ok, _} =
              Core.create_did(@p, %{number: n, trunk_id: trunk.id, tenant_id: tid}, @actor)

      csv = """
      number,destination_type,destination
      039990001,voicemail,101
      039990002,none,
      039990003,extension,101
      039990001,hangup,
      039990004,,
      """

      assert {:ok, %{items: items}} = Migration.csv_import(:numbers, scope, csv, @actor)
      assert Enum.map(items, & &1.status) == [:new, :new, :skipped, :skipped, :skipped]
      assert hd(Enum.at(items, 2).notes) =~ "not one of this company's numbers"
      assert hd(Enum.at(items, 4).notes) =~ "destination_type is empty"

      mine = Map.new(Core.list_dids(scope), &{&1.number, &1})
      assert mine["+97239990001"].destination_type == "voicemail"
      assert is_nil(mine["+97239990002"].destination_type)

      assert Migration.csv_template(:numbers, scope) =~ "number,destination_type,destination"
      assert Migration.csv_template(:numbers, @p) =~ "number,trunk,reseller,company"
    end
  end
end
