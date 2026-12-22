defmodule QPBX.Core.DialRulesTest do
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Core.DialRules

  @actor {:system, "test"}

  setup do
    t = tenant_fixture()
    s = Core.scope_for(user_fixture(t, "tenant_admin"))
    {:ok, a} = Core.create_extension(s, %{number: "101", name: "A"}, @actor)
    {:ok, b} = Core.create_extension(s, %{number: "102", name: "B"}, @actor)
    %{t: t, s: s, a: a, b: b}
  end

  defp rule(s, attrs), do: Core.create_dial_rule(s, attrs, @actor)

  defp decide(c, ext, number) do
    compiled = DialRules.of(c.t.id, Core.number_rule(c.s))
    {action, rule, level} = Core.dial_decision(compiled, ext && ext.id, number)
    {action, rule && rule.pattern, level}
  end

  test "the most specific target wins, then the most exact pattern; order never matters", c do
    {:ok, _} = rule(c.s, %{pattern: "05XXXXXXXX", action: "allow", name: "Mobiles"})
    {:ok, _} = rule(c.s, %{pattern: "+.", action: "block"})
    {:ok, g} = Core.create_dial_group(c.s, %{name: "Managers", extension_ids: [c.b.id]}, @actor)

    {:ok, _} =
      rule(c.s, %{target_type: "group", target_id: g.id, pattern: "00.", action: "allow"})

    {:ok, _} =
      rule(c.s, %{
        target_type: "extension",
        target_id: c.a.id,
        pattern: "0521234567",
        action: "block"
      })

    assert {:allow, "05XXXXXXXX", :tenant} = decide(c, c.a, "+972529999999")
    assert {:block, "+.", :tenant} = decide(c, c.a, "+97231234567")
    assert {:block, "+.", :tenant} = decide(c, c.a, "+441234567890")
    # 101's own rule, then nothing else of 101's matches: everyone's rules.
    assert {:block, "0521234567", :extension} = decide(c, c.a, "+972521234567")
    # 102's group allows abroad; at home the group has no rule: everyone's.
    assert {:allow, "00.", :group} = decide(c, c.b, "+441234567890")
    assert {:block, "+.", :tenant} = decide(c, c.b, "+97231234567")
    # The tenant's own routing (no extension): everyone's rules.
    assert {:allow, "05XXXXXXXX", :tenant} = decide(c, nil, "+972529999999")
  end

  test "no rules: blocked; equally exact block and allow: blocked", c do
    assert {:block, nil, nil} = decide(c, c.a, "+97231234567")
    {:ok, _} = rule(c.s, %{pattern: "03XXXXXXX", action: "allow"})
    {:ok, _} = rule(c.s, %{target_type: "tenant", pattern: "+9723XXXXXXX", action: "block"})
    assert {:block, "+9723XXXXXXX", :tenant} = decide(c, c.a, "+97231234567")
  end

  test "a rule held only while a time condition is open; the condition kept while used (#88)",
       c do
    weekdays = [%{days: [1, 2, 3, 4, 5], from: "09:00", to: "17:00"}]

    {:ok, tc} =
      Core.create_time_condition(c.s, %{name: "Office", code: 7, rules: weekdays}, @actor)

    {:ok, _} = rule(c.s, %{pattern: "00.", action: "allow", time_condition_id: tc.id})
    compiled = DialRules.of(c.t.id, Core.number_rule(c.s))
    # The fixture's tenant zone: a Monday at 10:00 and at 20:00 there.
    zone = compiled.zone

    at = fn h ->
      DateTime.new!(~D[2027-01-04], Time.new!(h, 0, 0), zone) |> DateTime.shift_zone!("Etc/UTC")
    end

    assert {:allow, %{pattern: "00."}, :tenant} =
             Core.dial_decision(compiled, c.a.id, "+441234567890", at.(10))

    assert {:block, nil, nil} = Core.dial_decision(compiled, c.a.id, "+441234567890", at.(20))

    assert {:error, cs} = Core.delete_time_condition(c.s, tc, @actor)
    assert %{id: ["is used by a dial rule"]} = errors_on(cs)

    other = tenant_fixture()
    os = Core.scope_for(user_fixture(other, "tenant_admin"))
    assert {:error, cs} = rule(os, %{pattern: "00.", action: "allow", time_condition_id: tc.id})
    assert %{time_condition_id: [_]} = errors_on(cs)
  end

  test "PINs: an allow rule's, checked, hashed, kept by id, never shown (#88)", c do
    pins = [%{name: "Dana", pin: "4831"}, %{name: "Lior", pin: "7290"}]
    {:ok, r} = rule(c.s, %{pattern: "00.", action: "allow", pins: pins})
    assert [%{name: "Dana", pin_hash: "$argon2" <> _}, %{name: "Lior"}] = r.pins
    assert {:allow, %{pins: [%{name: "Dana", hash: _} | _]}, _} = decide_rule(c, "+441234567890")

    # The list given whole: Dana kept by her id without her PIN, Lior gone, Noa added.
    [dana | _] = r.pins

    {:ok, r2} =
      Core.update_dial_rule(
        c.s,
        r,
        %{pins: [%{id: dana.id, name: "Dana"}, %{name: "Noa", pin: "5038"}]},
        @actor
      )

    assert [%{name: "Dana", pin_hash: hash}, %{name: "Noa"}] = r2.pins
    assert hash == dana.pin_hash

    for {attrs, field} <- [
          {%{pattern: "01.", action: "block", pins: pins}, :pins},
          {%{pattern: "02.", action: "allow", pins: [%{name: "A", pin: "1234"}]}, :pins},
          {%{pattern: "03.", action: "allow", pins: [%{name: "A"}]}, :pins},
          {%{
             pattern: "04.",
             action: "allow",
             pins: [%{name: "A", pin: "4831"}, %{name: "a", pin: "7290"}]
           }, :pins}
        ],
        do: assert(%{^field => [_ | _]} = errors_on(elem(rule(c.s, attrs), 1)))

    json = Jason.encode!(QPBX.Web.Api.Schemas.render(r2))
    refute json =~ "argon2" or json =~ ~s("4831")
    assert json =~ "Noa"
    log = Repo.all(from l in QPBX.Core.AuditLog, where: l.tenant_id == ^c.t.id)
    refute inspect(Enum.map(log, & &1.changes)) =~ "argon2"
  end

  defp decide_rule(c, number),
    do: Core.dial_decision(DialRules.of(c.t.id, Core.number_rule(c.s)), nil, number)

  test "mistakes and other tenants' targets are refused", c do
    assert {:error, cs} = rule(c.s, %{pattern: "52XXX", action: "block"})
    assert {"start with %{national}" <> _, _} = cs.errors[:pattern]
    assert {:error, cs} = rule(c.s, %{pattern: "05.", action: "maybe"})
    assert cs.errors[:action]
    assert {:error, cs} = rule(c.s, %{target_type: "extension", pattern: "05.", action: "block"})
    assert {"choose who it is for", _} = cs.errors[:target_id]

    other = Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))
    {:ok, x} = Core.create_extension(other, %{number: "101", name: "X"}, @actor)

    assert {:error, cs} =
             rule(c.s, %{
               target_type: "extension",
               target_id: x.id,
               pattern: "05.",
               action: "block"
             })

    assert {"is not this organization's", _} = cs.errors[:target_id]
    assert {:error, _} = Core.create_dial_group(c.s, %{name: "G", extension_ids: [x.id]}, @actor)

    {:ok, _} = rule(c.s, %{pattern: "05-X.", action: "block"})
    assert {:error, cs} = rule(c.s, %{pattern: "05X.", action: "allow"})
    assert cs.errors[:pattern]
  end

  test "an extension is in one group; deleting a group deletes its rules", c do
    {:ok, g1} =
      Core.create_dial_group(c.s, %{name: "One", extension_ids: [c.a.id, c.b.id]}, @actor)

    {:ok, g2} = Core.create_dial_group(c.s, %{name: "Two", extension_ids: [c.a.id]}, @actor)
    assert [_] = Core.get_dial_group!(c.s, g1.id).extension_ids

    {:ok, _} =
      rule(c.s, %{target_type: "group", target_id: g2.id, pattern: "00.", action: "allow"})

    {:ok, _} = Core.delete_dial_group(c.s, g2, @actor)
    assert [] = Core.list_dial_rules(c.s)
  end

  test "presets use the tenant's prefixes and add what is missing", c do
    names = %{:abroad => "Abroad", :outside => "Outside", {:class, "mobile"} => "Mobiles"}
    preset = &Core.apply_dial_preset(c.s, &1, &2, &3, names, @actor)

    # Mobiles only: from the platform's mobile prefixes at home, not offered without any.
    assert {:error, :unknown_preset} = preset.("only_mobile", "tenant", nil)
    platform = %Core.Scope{kind: :platform}

    for p <- ~w(+9725 +447),
        do: {:ok, _} = Core.create_number_class(platform, %{prefix: p, class: "mobile"}, @actor)

    assert {:ok, 2} = Core.apply_dial_preset(c.s, "only_mobile", "tenant", nil, names, @actor)
    assert {:ok, 0} = Core.apply_dial_preset(c.s, "only_mobile", "tenant", nil, names, @actor)
    assert {:ok, 1} = Core.apply_dial_preset(c.s, "no_abroad", "extension", c.a.id, names, @actor)
    assert ["+.", "00.", "05."] = Enum.map(Core.list_dial_rules(c.s), & &1.pattern)

    assert {:error, :unknown_preset} =
             Core.apply_dial_preset(c.s, "x", "tenant", nil, names, @actor)
  end

  test "rules are audited: what changed on create and update, what it was on delete", c do
    {:ok, r} = rule(c.s, %{pattern: "05XXXXXXXX", action: "block", name: "Mobiles"})
    {:ok, r} = Core.update_dial_rule(c.s, r, %{action: "allow"}, @actor)
    {:ok, _} = Core.delete_dial_rule(c.s, r, @actor)

    entries =
      Repo.all(
        from a in QPBX.Core.AuditLog,
          where: a.target_id == ^r.id,
          order_by: a.inserted_at,
          select: {a.action, a.changes, a.tenant_id}
      )

    assert [
             {"dial_rule.create", %{"pattern" => "05XXXXXXXX"}, tid},
             {"dial_rule.update", %{"action" => "allow"} = upd, tid},
             {"dial_rule.delete", %{"name" => "Mobiles", "action" => "allow"}, tid}
           ] = entries

    assert tid == c.t.id
    refute Map.has_key?(upd, "pattern")
  end
end
