defmodule QPBX.Migration.FusionPBXTest do
  use QPBX.DataCase, async: true

  import QPBX.Fixtures

  alias QPBX.{Core, Migration}

  @actor {:system, "test"}
  @wav <<"RIFF", 36::little-32, "WAVEfmt ", 16::little-32, 1::little-16, 1::little-16,
         8000::little-32, 16_000::little-32, 2::little-16, 16::little-16, "data", 0::little-32>>

  setup do
    t = tenant_fixture()
    p = %Core.Scope{kind: :platform}

    {:ok, trunk} =
      Core.create_trunk(
        p,
        %{name: "T", auth_mode: "ip", addresses: [%{host: "192.0.2.46"}]},
        @actor
      )

    {:ok, _} =
      Core.create_did(p, %{number: "+97235551000", trunk_id: trunk.id, tenant_id: t.id}, @actor)

    path = Path.join(System.tmp_dir!(), "fusion-#{System.unique_integer([:positive])}.tar.gz")
    write_export!(path, tables())
    on_exit(fn -> File.rm(path) end)
    %{scope: Core.scope_for(user_fixture(t, "tenant_admin")), path: path}
  end

  defp tables do
    %{
      "v_extensions" => [
        ext("101", "Reception", %{"outbound_caller_id_number" => "035551000"}),
        ext("102", "Dr. Cohen", %{
          "follow_me_uuid" => "fm1",
          "follow_me_enabled" => true,
          "forward_busy_enabled" => true,
          "forward_busy_destination" => "0521110003",
          "do_not_disturb" => true
        })
      ],
      "v_follow_me_destinations" => [
        %{
          "follow_me_uuid" => "fm1",
          "follow_me_destination" => "0521110002",
          "follow_me_order" => 1
        }
      ],
      "v_voicemails" => [
        %{
          "voicemail_id" => "101",
          "voicemail_password" => "4321",
          "voicemail_mail_to" => "desk@example.com",
          "voicemail_file" => "attach",
          "voicemail_enabled" => true,
          "greeting_id" => 1
        },
        %{"voicemail_id" => "102", "voicemail_password" => "1111", "voicemail_enabled" => false}
      ],
      "v_devices" => [
        %{
          "device_uuid" => "d1",
          "device_address" => "80:5E:C0:AA:01:01",
          "device_template" => "yealink/t46u"
        },
        %{"device_uuid" => "d2", "device_address" => "0004f2aa0999", "device_vendor" => "polycom"}
      ],
      "v_device_lines" => [
        %{"device_uuid" => "d1", "line_number" => "1", "user_id" => "101", "enabled" => true}
      ],
      "v_device_keys" => [
        %{
          "device_uuid" => "d1",
          "device_key_id" => 1,
          "device_key_type" => "blf",
          "device_key_value" => "102",
          "device_key_label" => "Cohen"
        },
        %{
          "device_uuid" => "d1",
          "device_key_id" => 2,
          "device_key_type" => "speed_dial",
          "device_key_value" => "0521110009"
        }
      ],
      "v_destinations" => [
        %{
          "destination_type" => "inbound",
          "destination_number" => "035551000",
          "destination_actions" => [
            %{"destination_app" => "transfer", "destination_data" => "101 XML dental"}
          ],
          "destination_conditions" => [
            %{
              "condition_field" => "caller_id_number",
              "condition_expression" => "0521234567",
              "condition_app" => "transfer",
              "condition_data" => "102 XML dental"
            }
          ]
        }
      ],
      "v_ring_groups" => [%{"ring_group_extension" => "600", "ring_group_name" => "Front desk"}],
      "v_call_block" => [
        %{
          "call_block_number" => "0599999999",
          "call_block_name" => "Spam",
          "call_block_direction" => "inbound",
          "call_block_enabled" => true
        },
        %{
          "call_block_number" => "1900",
          "call_block_direction" => "outbound",
          "call_block_enabled" => true
        }
      ],
      "v_contacts" => [%{"contact_uuid" => "c1", "contact_organization" => "Dental Supply"}],
      "v_contact_phones" => [%{"contact_uuid" => "c1", "phone_number" => "035559001"}]
    }
  end

  defp ext(n, name, more) do
    Map.merge(
      %{
        "extension" => n,
        "effective_caller_id_name" => name,
        "password" => "Secret-#{n}-pass",
        "call_timeout" => 25,
        "enabled" => true
      },
      more
    )
  end

  defp write_export!(path, tables) do
    files =
      [{~c"qpbx-export.json", Jason.encode!(%{source: "fusionpbx", format: 1, domain: "dental"})}] ++
        for({t, rows} <- tables, do: {~c"db/#{t}.json", Jason.encode!(rows)}) ++
        [
          {~c"files/voicemail/101/greeting_1.wav", @wav},
          {~c"files/music/dental/8000/calm.wav", @wav}
        ]

    :ok = :erl_tar.create(String.to_charlist(path), files, [:compressed])
  end

  defp by_name(items), do: Map.new(items, &{&1.name, &1})

  test "extensions, phones, voicemail, numbers, contacts; the rest named", %{
    scope: scope,
    path: path
  } do
    assert {:ok, %{items: dry}} = Migration.fusionpbx_dry_run(scope, path)
    assert Core.list_extensions(scope) == []
    assert by_name(dry)["101 Reception"].status == :partial

    assert {:ok, %{items: items}} = Migration.fusionpbx_import(scope, path, @actor)
    i = by_name(items)

    assert "key 2 (speed_dial 0521110009) is not carried over" in i["101 Reception"].notes

    assert [%{status: :new}] = Enum.filter(items, &(&1.kind == :did))
    assert [%{status: :new} = by_caller] = Enum.filter(items, &(&1.kind == :inbound_rule))
    assert by_caller.name =~ "callers 0521234567"

    assert i["0599999999 Spam"].status == :new
    assert i["1900"].notes == ["only incoming calls from a number are blocked here"]
    assert i["600 Front desk"].status == :skipped
    assert i["phone 0004f2aa0999"].notes == ["no line on it registers as an extension"]
    assert i["Dental Supply"].status == :new

    exts = Map.new(Core.list_extensions(scope), &{&1.number, &1})
    [phone] = exts["101"].devices
    assert phone.mac == "805ec0aa0101"
    assert phone.model == "Yealink T46U"
    assert [%{position: 1, extension: "102", label: "Cohen"}] = phone.keys
    assert phone.sip_credential.username == "101"

    assert exts["102"].follow_me_enabled
    assert exts["102"].dnd
    assert exts["102"].forward_busy == "+972521110003"

    assert {:ok, %{items: again}} = Migration.fusionpbx_import(scope, path, @actor)
    # A number's destination is set again on every run.
    refute Enum.any?(again, &(&1.status == :new and &1.kind != :did))
  end

  test "an archive that is not an export is refused", %{scope: scope} do
    path = Path.join(System.tmp_dir!(), "other-#{System.unique_integer([:positive])}.tar.gz")
    :ok = :erl_tar.create(String.to_charlist(path), [{~c"x.txt", "x"}], [:compressed])
    on_exit(fn -> File.rm(path) end)
    assert Migration.fusionpbx_dry_run(scope, path) == {:error, :not_an_export}
  end
end
