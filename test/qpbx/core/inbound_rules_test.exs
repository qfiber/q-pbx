defmodule QPBX.Core.InboundRulesTest do
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Core.InboundRules

  @actor {:system, "test"}

  setup do
    t = tenant_fixture()
    s = Core.scope_for(user_fixture(t, "tenant_admin"))
    p = %Core.Scope{kind: :platform}

    {:ok, trunk} =
      Core.create_trunk(
        p,
        %{name: "T", auth_mode: "ip", addresses: [%{host: "192.0.2.5"}]},
        @actor
      )

    {:ok, sales} =
      Core.create_did(p, %{number: "+97231110001", trunk_id: trunk.id, tenant_id: t.id}, @actor)

    {:ok, main} =
      Core.create_did(p, %{number: "+97231110002", trunk_id: trunk.id, tenant_id: t.id}, @actor)

    {:ok, ext} = Core.create_extension(s, %{number: "101", name: "A"}, @actor)
    %{t: t, s: s, sales: sales, main: main, ext: ext}
  end

  defp rule(c, attrs), do: Core.create_inbound_rule(c.s, attrs, @actor)

  defp decide(c, did, caller) do
    case Core.inbound_decision(
           InboundRules.of(c.t.id, Core.number_rule(c.s)),
           did && did.id,
           caller
         ) do
      nil -> nil
      r -> {r.action, r.pattern || r.match}
    end
  end

  test "the most exact pattern wins across the number and the company; then private, then everyone",
       c do
    {:ok, _} =
      rule(c, %{match: "number", pattern: "0501234567", action: "block", name: "Spammer"})

    {:ok, _} = rule(c, %{did_id: c.sales.id, match: "everyone", action: "block"})
    {:ok, _} = rule(c, %{did_id: c.sales.id, match: "number", pattern: "05X.", action: "allow"})

    {:ok, _} =
      rule(c, %{
        match: "private",
        action: "send",
        destination_type: "voicemail",
        destination_id: c.ext.id
      })

    # Sales allows only mobiles; the company's exact block still wins for the spammer.
    assert decide(c, c.sales, "+972521112222") == {"allow", "05X."}
    assert decide(c, c.sales, "+97221112222") == {"block", "everyone"}
    assert decide(c, c.sales, "+972501234567") == {"block", "0501234567"}
    # Private callers: their rule, before the number's "everyone".
    assert decide(c, c.sales, :private) == {"send", "private"}
    # The main number: only the company's rules.
    assert decide(c, c.main, "+97221112222") == nil
    assert decide(c, c.main, "+972501234567") == {"block", "0501234567"}
    # Equally exact: the number's own rule.
    {:ok, _} =
      rule(c, %{did_id: c.main.id, match: "number", pattern: "0501234567", action: "allow"})

    assert decide(c, c.main, "+972501234567") == {"allow", "0501234567"}
  end

  test "checks: a pattern for numbers, a destination for send, the tenant's own number and destination",
       c do
    assert {:error, cs} = rule(c, %{match: "number", action: "block"})
    assert cs.errors[:pattern]
    assert {:error, cs} = rule(c, %{match: "private", action: "send"})
    assert cs.errors[:destination_type]

    assert {:error, cs} =
             rule(c, %{did_id: Ecto.UUID.generate(), match: "everyone", action: "block"})

    assert cs.errors[:did_id]

    assert {:error, cs} =
             rule(c, %{
               match: "everyone",
               action: "send",
               destination_type: "ivr",
               destination_id: Ecto.UUID.generate()
             })

    assert cs.errors[:destination_id]

    # One "private" and one "everyone" rule per place; a block clears any destination.
    {:ok, r} =
      rule(c, %{match: "everyone", action: "block", destination_type: "hangup", pattern: "123"})

    assert %{pattern: nil, destination_type: nil} = r
    assert {:error, cs} = rule(c, %{match: "everyone", action: "allow"})
    assert cs.errors[:pattern]
  end

  test "rules are audited: created and deleted, with what the rule was", c do
    {:ok, r} =
      rule(c, %{match: "number", pattern: "0501234567", action: "block", name: "Spammer"})

    {:ok, _} = Core.delete_inbound_rule(c.s, r, @actor)

    assert [
             {"inbound_rule.create", %{"name" => "Spammer"}},
             {"inbound_rule.delete", %{"name" => "Spammer", "action" => "block"}}
           ] =
             Repo.all(
               from a in QPBX.Core.AuditLog,
                 where: a.target_id == ^r.id,
                 order_by: a.inserted_at,
                 select: {a.action, a.changes}
             )
  end
end
