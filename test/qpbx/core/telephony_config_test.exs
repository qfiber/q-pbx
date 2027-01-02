defmodule QPBX.Core.TelephonyConfigTest do
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Core.{Countries, NumberRule, Numbers, Scope}
  alias QPBX.Events.{ConfigChanged, SipCredentialsChanged}

  @actor {:system, "test"}

  setup do
    plan = plan_fixture(max_extensions: 2)
    t = tenant_fixture(plan_id: plan.id)
    other = tenant_fixture()

    %{
      t: t,
      scope: Core.scope_for(user_fixture(t)),
      other: Core.scope_for(user_fixture(other)),
      platform: Core.scope_for(platform_admin_fixture())
    }
  end

  defp ext!(scope, number),
    do: elem(Core.create_extension(scope, %{number: number, name: "E#{number}"}, @actor), 1)

  defp trunk!(scope, host, attrs \\ %{}) do
    {:ok, trunk} =
      Core.create_trunk(
        scope,
        Map.merge(%{name: "T #{host}", auth_mode: "ip", addresses: [%{host: host}]}, attrs),
        @actor
      )

    trunk
  end

  describe "extensions and devices" do
    test "create within the plan limit, announced; isolated from other tenants", %{
      scope: scope,
      other: other
    } do
      QPBX.Events.subscribe(ConfigChanged)
      e = ext!(scope, "101")
      assert_receive {:event, %ConfigChanged{kind: "extensions"}}
      _ = ext!(scope, "102")
      assert {:error, cs} = Core.create_extension(scope, %{number: "103", name: "x"}, @actor)
      assert errors_on(cs)[:number] == ["the plan allows 2 extensions"]
      assert {:error, cs} = Core.create_extension(other, %{number: "0101", name: "x"}, @actor)
      assert errors_on(cs)[:number]
      assert_raise Ecto.NoResultsError, fn -> Core.get_extension!(other, e.id) end
      assert Core.list_extensions(other) == []
    end

    test "feature fields are validated", %{scope: scope} do
      e = ext!(scope, "101")

      assert {:ok, e} =
               Core.update_extension(
                 scope,
                 e,
                 %{
                   dnd: true,
                   forward_busy: "+97221234567",
                   follow_me_numbers: ["102", "+972501234567"]
                 },
                 @actor
               )

      assert e.dnd

      assert {:error, cs} =
               Core.update_extension(
                 scope,
                 e,
                 %{forward_always: "02-123", no_answer_seconds: 1},
                 @actor
               )

      assert errors_on(cs)[:forward_always] && errors_on(cs)[:no_answer_seconds]
    end

    test "a device has its own SIP login, shown once; deleting removes it", %{t: t, scope: scope} do
      QPBX.Events.subscribe(SipCredentialsChanged)
      e = ext!(scope, "101")

      assert {:ok, d, password} =
               Core.add_device(
                 scope,
                 e,
                 %{label: "desk", kind: "desk_phone", mac: "00:0B:82:AA:BB:CC"},
                 @actor
               )

      assert d.mac == "000b82aabbcc"
      assert d.sip_credential.username == "101-desk"
      assert String.length(password) == 24
      assert_receive {:event, %SipCredentialsChanged{}}
      %{rows: rows} = Repo.query!("SELECT key_name FROM kamailio.credentials")
      assert ["101-desk@#{t.sip_domain}"] in rows

      assert {:error, cs} = Core.add_device(scope, e, %{label: "desk", kind: "softphone"}, @actor)
      assert errors_on(cs)[:label]
      assert {:ok, _, new} = Core.reset_device_password(scope, d.id, @actor)
      refute new == password
      {:ok, _} = Core.delete_device(scope, d.id, @actor)
      assert Repo.all(QPBX.Core.SipCredential) == []
    end

    test "one device may log in as the extension number itself", %{t: t, scope: scope} do
      e = ext!(scope, "105")
      assert {:ok, d, _} = Core.add_device(scope, e, %{label: "", kind: "softphone"}, @actor)
      assert d.label == "" and d.sip_credential.username == "105"
      %{rows: rows} = Repo.query!("SELECT key_name FROM kamailio.credentials")
      assert ["105@#{t.sip_domain}"] in rows
      assert {:error, cs} = Core.add_device(scope, e, %{kind: "desk_phone"}, @actor)
      assert errors_on(cs)[:label]
      assert {:ok, _, _} = Core.add_device(scope, e, %{label: "desk", kind: "desk_phone"}, @actor)
    end

    test "deleting an extension removes its devices' logins", %{scope: scope} do
      e = ext!(scope, "101")
      {:ok, _, _} = Core.add_device(scope, e, %{label: "a", kind: "softphone"}, @actor)
      {:ok, _, _} = Core.add_device(scope, e, %{label: "b", kind: "mobile"}, @actor)
      {:ok, _} = Core.delete_extension(scope, e, @actor)
      assert Repo.all(QPBX.Core.SipCredential) == []
    end
  end

  describe "trunks" do
    test "platform trunk with several addresses; registration needs a login, stored encrypted", %{
      platform: p
    } do
      t =
        trunk!(p, "192.0.2.10", %{
          addresses: [
            %{host: "192.0.2.10", priority: 1},
            %{host: "sip.carrier.example", priority: 2, transport: "tcp"}
          ]
        })

      assert length(t.addresses) == 2

      assert {:error, cs} =
               Core.create_trunk(
                 p,
                 %{name: "R", auth_mode: "registration", addresses: [%{host: "sip.x.example"}]},
                 @actor
               )

      assert errors_on(cs)[:username] && errors_on(cs)[:password]

      {:ok, r} =
        Core.create_trunk(
          p,
          %{
            name: "R",
            auth_mode: "registration",
            username: "u",
            password: "s3cret-pass",
            addresses: [%{host: "sip.x.example"}]
          },
          @actor
        )

      %{rows: [[raw]]} =
        Repo.query!("SELECT password FROM trunks WHERE id = $1", [Ecto.UUID.dump!(r.id)])

      refute raw =~ "s3cret-pass"
      assert Core.get_trunk!(p, r.id).password == "s3cret-pass"
      refute Enum.any?(Repo.all(QPBX.Core.AuditLog), &Map.has_key?(&1.changes, "password"))
    end

    test "bad addresses and own-number caller ID rules", %{platform: p} do
      assert {:error, cs} =
               Core.create_trunk(
                 p,
                 %{name: "X", auth_mode: "ip", addresses: [%{host: "not a host"}]},
                 @actor
               )

      assert errors_on(cs)[:addresses]

      assert {:error, cs} =
               Core.create_trunk(
                 p,
                 %{
                   name: "X",
                   auth_mode: "ip",
                   caller_id_mode: "own_number",
                   addresses: [%{host: "192.0.2.1"}]
                 },
                 @actor
               )

      assert errors_on(cs)[:default_caller_id]

      assert {:error, cs} =
               Core.create_trunk(p, %{name: "X", auth_mode: "ip", addresses: []}, @actor)

      assert errors_on(cs)[:addresses]

      # Spaces pasted around an address are not kept (#108).
      hosts = [%{host: " 192.0.2.77"}, %{host: "sip.carrier.example\n"}]

      assert {:ok, trunk} =
               Core.create_trunk(p, %{name: "S", auth_mode: "ip", addresses: hosts}, @actor)

      assert Enum.map(trunk.addresses, & &1.host) == ["192.0.2.77", "sip.carrier.example"]

      # SRTP's keys travel in the SIP: TLS on every address, also after a later change.
      tls = %{host: "192.0.2.1", port: 5061, transport: "tls"}
      srtp = %{name: "X", auth_mode: "ip", srtp: true, addresses: [tls, %{host: "192.0.2.2"}]}
      assert {:error, cs} = Core.create_trunk(p, srtp, @actor)
      assert errors_on(cs)[:srtp]
      assert {:ok, trunk} = Core.create_trunk(p, %{srtp | addresses: [tls]}, @actor)

      assert {:error, cs} =
               Core.update_trunk(p, trunk, %{addresses: [%{host: "192.0.2.3"}]}, @actor)

      assert errors_on(cs)[:srtp]
    end

    test "our address for a carrier is an IPv4 address, and Kamailio's table has it", %{
      platform: p
    } do
      attrs = %{name: "Line", auth_mode: "ip", addresses: [%{host: "10.99.0.1"}]}
      own = &Core.create_trunk(p, Map.put(attrs, :own_address, &1), @actor)

      for bad <- ["pbx.example.com", "2001:db8::1", "10.20.30", "10.20.30.040", "10.20.30.40;x=1"] do
        assert {:error, cs} = own.(bad)
        assert errors_on(cs)[:own_address] == ["an IPv4 address"]
      end

      v6 = %{attrs | addresses: [%{host: "2001:db8::50"}]}

      assert {:error, cs} =
               Core.create_trunk(p, Map.put(v6, :own_address, "10.20.30.40"), @actor)

      assert errors_on(cs)[:own_address] == ["not for an IPv6 carrier"]

      assert {:ok, trunk} = own.(" 10.20.30.40 ")

      rows = fn ->
        Repo.query!("SELECT key_value FROM kamailio.trunks WHERE key_name = $1", [
          "own:#{trunk.edge_id}"
        ]).rows
      end

      assert rows.() == [["10.20.30.40"]]
      assert {:ok, trunk} = Core.update_trunk(p, trunk, %{own_address: ""}, @actor)
      assert {trunk.own_address, rows.()} == {nil, []}
    end

    test "an IP trunk address belongs to one IP trunk across tenants", %{
      platform: p,
      scope: scope
    } do
      _ = trunk!(p, "192.0.2.20")

      assert {:error, cs} =
               Core.create_trunk(
                 scope,
                 %{name: "Mine", auth_mode: "ip", addresses: [%{host: "192.0.2.20"}]},
                 @actor
               )

      assert errors_on(cs)[:addresses] == ["an address is already used by another IP trunk"]
      mine = trunk!(scope, "198.51.100.5")
      assert [%{id: id}] = Core.list_trunks(scope)
      assert id == mine.id
      refute Enum.any?(Core.list_trunks(p), &(&1.id == mine.id))
    end
  end

  describe "DIDs" do
    test "platform assigns, tenant points it at its own extension only", %{
      t: t,
      scope: scope,
      other: other,
      platform: p
    } do
      trunk = trunk!(p, "192.0.2.30")

      {:ok, did} =
        Core.create_did(p, %{number: "+97221234567", trunk_id: trunk.id, tenant_id: t.id}, @actor)

      {:ok, backup} =
        Core.create_did(
          p,
          %{number: "+97231234567", trunk_id: trunk.id, alias_of_id: did.id},
          @actor
        )

      assert backup.tenant_id == t.id
      e = ext!(scope, "101")

      assert {:ok, did} =
               Core.set_did_destination(
                 scope,
                 Core.get_did!(scope, did.id),
                 %{destination_type: "extension", destination_id: e.id},
                 @actor
               )

      assert did.destination_id == e.id

      # Its own hold music; moved to another tenant, the destination and the music go.
      music = Ecto.UUID.generate()

      assert {:ok, %{hold_prompt_id: ^music, destination_id: kept}} =
               Core.set_did_destination(scope, did, %{"hold_prompt_id" => music}, @actor)

      assert kept == e.id

      {:ok, moved} = Core.update_did(p, did, %{tenant_id: other.tenant_id}, @actor)
      assert %{hold_prompt_id: nil, destination_type: nil} = moved
      {:ok, _} = Core.update_did(p, moved, %{tenant_id: t.id}, @actor)
      did = Core.get_did!(scope, did.id)

      assert {:error, :backup_number} =
               Core.set_did_destination(
                 scope,
                 Core.get_did!(scope, backup.id),
                 %{destination_type: "external", destination_number: "+972501234567"},
                 @actor
               )

      foreign = ext!(other, "201")

      assert {:error, cs} =
               Core.set_did_destination(
                 scope,
                 did,
                 %{destination_type: "extension", destination_id: foreign.id},
                 @actor
               )

      assert errors_on(cs)[:destination_id]

      # Straight to voicemail: also only this tenant's extensions; hang up needs nothing else.
      assert {:error, cs} =
               Core.set_did_destination(
                 scope,
                 did,
                 %{destination_type: "voicemail", destination_id: foreign.id},
                 @actor
               )

      assert errors_on(cs)[:destination_id]

      assert {:ok, %{destination_type: "voicemail"}} =
               Core.set_did_destination(
                 scope,
                 did,
                 %{destination_type: "voicemail", destination_id: e.id},
                 @actor
               )

      assert {:ok, %{destination_type: "hangup", destination_id: nil}} =
               Core.set_did_destination(scope, did, %{destination_type: "hangup"}, @actor)

      assert {:error, cs} =
               Core.set_did_destination(scope, did, %{destination_type: "paging"}, @actor)

      assert errors_on(cs)[:destination_type]
      assert_raise Ecto.NoResultsError, fn -> Core.get_did!(other, did.id) end

      # Moving the number to another tenant clears its destination and moves its backup.
      other_tid = other.tenant_id
      {:ok, moved} = Core.update_did(p, did, %{tenant_id: other_tid}, @actor)
      assert moved.destination_type == nil
      assert Core.get_did!(p, backup.id).tenant_id == other_tid
    end

    test "numbers are E.164 and unique", %{platform: p} do
      trunk = trunk!(p, "192.0.2.31")
      assert {:error, cs} = Core.create_did(p, %{number: "021234567", trunk_id: trunk.id}, @actor)
      assert errors_on(cs)[:number]
      {:ok, _} = Core.create_did(p, %{number: "+97221234568", trunk_id: trunk.id}, @actor)

      assert {:error, cs} =
               Core.create_did(p, %{number: "+97221234568", trunk_id: trunk.id}, @actor)

      assert errors_on(cs)[:number]
    end
  end

  describe "outbound and emergency routes" do
    test "ordered trunks from the platform and the tenant's own; not another tenant's", %{
      scope: scope,
      other: other,
      platform: p
    } do
      shared = trunk!(p, "192.0.2.40")
      mine = trunk!(scope, "198.51.100.40")
      theirs = trunk!(other, "203.0.113.40")

      assert Enum.map(Core.trunk_choices(scope), & &1.id) |> Enum.sort() ==
               Enum.sort([shared.id, mine.id])

      {:ok, r} =
        Core.create_route(
          scope,
          %{
            name: "IL",
            prefixes: ["+972"],
            destination_class: "local",
            trunk_ids: [mine.id, shared.id]
          },
          @actor
        )

      assert Core.get_route!(scope, r.id).trunk_ids == [mine.id, shared.id]

      {:ok, _} =
        Core.update_route(scope, Core.get_route!(scope, r.id), %{trunk_ids: [shared.id]}, @actor)

      assert Core.get_route!(scope, r.id).trunk_ids == [shared.id]

      assert {:error, cs} =
               Core.create_route(
                 scope,
                 %{name: "X", destination_class: "local", trunk_ids: [theirs.id]},
                 @actor
               )

      assert errors_on(cs)[:trunk_ids]

      assert {:error, cs} =
               Core.create_route(
                 scope,
                 %{
                   name: "X",
                   destination_class: "local",
                   prefixes: ["972"],
                   trunk_ids: [shared.id]
                 },
                 @actor
               )

      assert errors_on(cs)[:prefixes]

      assert {:error, cs} =
               Core.create_route(
                 scope,
                 %{name: "X", destination_class: "lunar", trunk_ids: [shared.id]},
                 @actor
               )

      assert errors_on(cs)[:destination_class]

      # A trunk in use cannot be deleted.
      assert {:error, cs} = Core.delete_trunk(p, shared, @actor)
      assert errors_on(cs)[:id]
    end

    test "an emergency number of the company's country cannot be a number inside it",
         %{scope: scope, platform: p} do
      shared = trunk!(p, "192.0.2.51")
      {:ok, _} = Core.create_extension(scope, %{number: "102", name: "Before"}, @actor)
      {:ok, _} = Core.create_emergency_route(p, %{number: "101", trunk_id: shared.id}, @actor)
      {:ok, _} = Core.create_emergency_route(p, %{number: "102", trunk_id: shared.id}, @actor)

      # The company has no number format of its own: the platform's country (Israel).
      assert ["101", "102"] = Core.emergency_numbers(scope.tenant_id)

      assert {:error, cs} = Core.create_extension(scope, %{number: "101", name: "A"}, @actor)
      assert "is an emergency number" in errors_on(cs).number

      assert {:error, cs} =
               Core.create_ring_group(
                 scope,
                 %{name: "G", number: "101", strategy: "all"},
                 @actor
               )

      assert "is an emergency number" in errors_on(cs).number
      assert {:ok, _} = Core.create_extension(scope, %{number: "103", name: "B"}, @actor)
      # Another country's emergency numbers are free here.
      {:ok, _} =
        Core.create_emergency_route(
          p,
          %{number: "911", country_code: "1", trunk_id: shared.id},
          @actor
        )

      assert {:ok, _} =
               Core.create_ring_group(
                 scope,
                 %{name: "C", number: "911", strategy: "all"},
                 @actor
               )

      # A number made before its emergency route is named for the platform.
      assert [%{numbers: ["102"]}] = Core.emergency_clashes()
    end

    test "emergency routes use platform trunks only", %{scope: scope, platform: p} do
      shared = trunk!(p, "192.0.2.50")
      mine = trunk!(scope, "198.51.100.50")

      assert {:ok, _} =
               Core.create_emergency_route(p, %{number: "100", trunk_id: shared.id}, @actor)

      assert {:error, cs} =
               Core.create_emergency_route(p, %{number: "101", trunk_id: mine.id}, @actor)

      assert errors_on(cs)[:trunk_id]

      assert {:error, cs} =
               Core.create_emergency_route(p, %{number: "100", trunk_id: shared.id}, @actor)

      assert errors_on(cs)[:number]

      # Given no country, the platform's (Israel here); another country may have the same number.
      assert [%{country_code: "972"}] = Core.list_emergency_routes()

      assert {:ok, %{country_code: "1"}} =
               Core.create_emergency_route(
                 p,
                 %{number: "100", country_code: "1", trunk_id: shared.id},
                 @actor
               )

      assert {:error, cs} =
               Core.create_emergency_route(
                 p,
                 %{number: "911", country_code: "+1", trunk_id: shared.id},
                 @actor
               )

      assert errors_on(cs)[:country_code]
    end
  end

  describe "number rules and classes" do
    test "no country is built in: until the platform sets one, no company can be created", %{
      platform: p
    } do
      Repo.delete_all(from r in NumberRule, where: is_nil(r.tenant_id))
      rule = Core.number_rule(p)
      assert rule.country_code == nil
      assert Core.to_e164(p, "+442079460123") == {:ok, "+442079460123"}
      assert Core.to_e164(p, "02079460123") == :error

      assert Numbers.classify("+442079460123", rule, Core.telephony_platform()) ==
               "international"

      attrs = %{
        name: "First",
        slug: "first-#{unique()}",
        timezone: "Europe/London",
        locale: "en",
        plan_id: plan_fixture().id
      }

      assert {:error, cs} = Core.create_tenant(attrs, @actor)
      assert errors_on(cs)[:base]
      {:ok, _} = Core.put_number_rule(p, Core.number_format_of("GB"), @actor)
      assert {:ok, t} = Core.create_tenant(attrs, @actor)
      scope = Core.scope_for(user_fixture(t))
      assert Core.to_e164(scope, "02079460123") == {:ok, "+442079460123"}
      # Call control reads the same rule (it had Israel's, whatever the platform's was).
      assert Core.telephony_tenant(t.id).rule.country_code == "44"
    end

    test "every listed country is a valid number format", %{platform: p} do
      for code <- Countries.codes() do
        cs = Core.change_number_rule(%NumberRule{}, Core.number_format_of(code))
        assert cs.valid?, "#{code}: #{inspect(cs.errors)}"
      end

      for code <- Countries.with_tone() do
        assert Core.ring_tone(%{ring_tone: code, country_code: nil}) =~ ~r/\A[%(),;0-9]+\z/
      end

      refute Core.change_number_rule(Core.number_rule(p), %{ring_tone: "XX"}).valid?
    end

    test "the ring tone: the one chosen, else the country code's, else the recommended one" do
      assert Core.ring_tone(%{ring_tone: nil, country_code: "972"}) == "%(1000,3000,400)"
      assert Core.ring_tone(%{ring_tone: "US", country_code: "972"}) == "%(2000,4000,440,480)"
      assert Core.ring_tone(%{ring_tone: nil, country_code: "355"}) == "%(1000,4000,425)"
    end

    test "a platform default; a tenant override and its reset", %{
      scope: scope,
      platform: p
    } do
      assert Core.number_rule(scope).country_code == "972"
      assert Core.to_e164(scope, "02-123-4567") == {:ok, "+97221234567"}

      {:ok, _} =
        Core.put_number_rule(
          p,
          %{country_code: "44", national_prefix: "0", international_prefixes: ["00"]},
          @actor
        )

      assert Core.number_rule(scope).country_code == "44"
      {:ok, _} = Core.put_number_rule(scope, %{area_code: "2"}, @actor)
      {:ok, _} = Core.put_number_rule(scope, %{country_code: "44", area_code: "3"}, @actor)
      assert Core.to_e164(scope, "1234567") == {:ok, "+4431234567"}
      {:ok, _} = Core.reset_number_rule(scope, @actor)
      assert Core.number_rule(scope).area_code == nil
      assert {:error, cs} = Core.put_number_rule(p, %{country_code: "+972"}, @actor)
      assert errors_on(cs)[:country_code]
    end

    test "a company's country is the platform's to set: the company can neither change nor drop it",
         %{scope: scope, platform: p} do
      tid = scope.tenant_id

      # Its own calls abroad would become calls at home, past its plan.
      for attrs <- [%{country_code: "44"}, %{"country_code" => "44"}, %{country_code: nil}] do
        assert {:error, cs} = Core.put_number_rule(scope, attrs, @actor)
        assert errors_on(cs)[:country_code]
      end

      assert Core.number_rule(scope).country_code == "972"

      {:ok, _} = Core.put_tenant_number_rule(p, tid, Core.number_format_of("GB"), @actor)
      {:ok, own} = Core.put_number_rule(scope, %{area_code: "20"}, @actor)
      assert %{country_code: "44", area_code: "20"} = own
      assert {:error, cs} = Core.put_number_rule(scope, %{country_code: "972"}, @actor)
      assert errors_on(cs)[:country_code]
      assert {:error, :other_country} = Core.reset_number_rule(scope, @actor)
      assert Core.number_rule(scope).country_code == "44"

      {:ok, _} = Core.reset_tenant_number_rule(p, tid, @actor)
      assert Core.number_rule(scope).country_code == "972"
    end

    test "special numbers are the platform's: a tenant cannot add its own", %{
      scope: scope,
      platform: p
    } do
      {:ok, _} = Core.put_number_rule(p, %{country_code: "972", special_numbers: ["1XX"]}, @actor)

      {:ok, own} =
        Core.put_number_rule(
          scope,
          %{country_code: "972", area_code: "3", special_numbers: ["00XXXXXXXXXXXXX"]},
          @actor
        )

      assert own.special_numbers == []
      assert Core.number_rule(scope).special_numbers == ["1XX"]
      refute Numbers.special?("00441234567890", Core.number_rule(scope))

      # A row written before this rule (or by hand) changes nothing either.
      QPBX.Repo.update!(Ecto.Changeset.change(own, special_numbers: ["00XXXXXXXXXXXXX"]))
      assert Core.number_rule(scope).special_numbers == ["1XX"]
    end

    test "special numbers per country: a company has its own country's, set by the platform", %{
      scope: scope,
      platform: p
    } do
      {:ok, _} = Core.put_number_rule(p, %{country_code: "972", special_numbers: ["1XX"]}, @actor)
      {:ok, _} = Core.put_tenant_number_rule(p, scope.tenant_id, %{country_code: "44"}, @actor)
      # Not the platform country's: another country's short numbers mean nothing there.
      assert Core.number_rule(scope).special_numbers == []

      put = &Core.put_special_numbers(p, %{country_code: &1, numbers: &2}, @actor)
      {:ok, s} = put.("44", ["1XX"])
      assert {:ok, %{id: id}} = put.("44", ["1XX", "0800XXXXXXX"])
      assert id == s.id
      rule = Core.number_rule(scope)
      assert Numbers.special?("08001234567", rule)
      assert Core.telephony_tenant(scope.tenant_id).rule.special_numbers == rule.special_numbers

      assert {:error, cs} = put.("972", ["1XX"])
      assert errors_on(cs)[:country_code]
      assert {:error, cs} = put.("1", ["abc"])
      assert errors_on(cs)[:numbers]
      assert {:error, _} = put.("1", [])

      {:ok, _} = Core.delete_special_numbers(p, s.id, @actor)
      assert Core.number_rule(scope).special_numbers == []
    end

    test "class prefixes (the high-cost list is class premium)", %{platform: p} do
      {:ok, c} = Core.create_number_class(p, %{prefix: "+9725", class: "mobile"}, @actor)

      assert {:error, cs} =
               Core.create_number_class(p, %{prefix: "+9725", class: "mobile"}, @actor)

      assert errors_on(cs)[:prefix]

      assert {:error, cs} =
               Core.create_number_class(p, %{prefix: "+1900", class: "expensive"}, @actor)

      assert errors_on(cs)[:class]
      {:ok, _} = Core.delete_number_class(p, c.id, @actor)
      assert Core.list_number_classes() == []
    end
  end

  describe "Kamailio views" do
    test "dispatcher has IP trunks only, by priority; the trunks table names registrars", %{
      platform: p,
      scope: scope
    } do
      {:ok, ip} =
        Core.create_trunk(
          p,
          %{
            name: "IP",
            auth_mode: "ip",
            addresses: [
              %{host: "2001:db8::4", priority: 1},
              %{host: "2001:db8::5", port: 5080, transport: "tcp", priority: 2}
            ]
          },
          @actor
        )

      {:ok, reg} =
        Core.create_trunk(
          scope,
          %{
            name: "Reg",
            auth_mode: "registration",
            username: "u",
            password: "secret-pw",
            addresses: [%{host: "sip.reg.example"}]
          },
          @actor
        )

      assert is_integer(ip.edge_id) and reg.edge_id > ip.edge_id

      %{rows: rows} =
        Repo.query!(
          "SELECT setid, destination, priority, attrs FROM kamailio.dispatcher ORDER BY priority DESC"
        )

      assert [
               [sid, "sip:[2001:db8::4]:5060", 99, attrs],
               [sid, "sip:[2001:db8::5]:5080;transport=tcp", 98, _]
             ] = rows

      assert sid == ip.edge_id
      assert attrs == "weight=1;trunk=#{ip.id};edge=#{ip.edge_id}"

      %{rows: trunks} = Repo.query!("SELECT key_name, key_value FROM kamailio.trunks")
      assert ["#{ip.edge_id}", "#{ip.id};;ip;"] in trunks

      assert [
               "#{reg.edge_id}",
               "#{reg.id};#{scope.tenant_id};registration;sip:sip.reg.example:5060"
             ] in trunks

      assert ["reg:#{reg.id}", "#{reg.edge_id}"] in trunks
      refute Enum.any?(Repo.query!("SELECT * FROM kamailio.uacreg").rows)
    end

    test "allow list: platform and tenant SIP allows, not blocks or expired ones", %{scope: scope} do
      actor = @actor

      {:ok, _} =
        QPBX.Firewall.create_entry(
          %{
            level: "tenant",
            tenant_id: scope.tenant_id,
            kind: "allow",
            scope: "sip",
            cidr: "198.51.100.0/29",
            reason: "office"
          },
          actor
        )

      {:ok, _} =
        QPBX.Firewall.create_entry(
          %{level: "platform", kind: "block", scope: "sip", cidr: "203.0.113.9", reason: "bad"},
          actor
        )

      %{rows: rows} = Repo.query!("SELECT grp, ip_addr, mask, tag FROM kamailio.address")
      assert [2, "198.51.100.0", 29, scope.tenant_id] in rows
      refute Enum.any?(rows, fn [_, ip | _] -> ip == "203.0.113.9" end)
      # Let the firewall sync these entries started finish before the test's database goes.
      _ = QPBX.Firewall.sync_status()
    end
  end

  test "a platform scope is required for platform data", %{scope: scope} do
    assert_raise FunctionClauseError, fn -> Core.create_did(scope, %{}, @actor) end
    assert_raise FunctionClauseError, fn -> Core.create_emergency_route(scope, %{}, @actor) end
    assert %Scope{kind: :tenant} = scope
  end
end
