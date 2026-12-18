defmodule QPBX.Repo.Migrations.AllowOutsideForExisting do
  @moduledoc """
  An outside number now goes out only when a dial rule allows it (before: unless one blocked
  it). Every existing company gets one rule for everyone allowing every outside number, so its
  calls go on as before; its own rules, all more exact or equally exact blocks, still win.
  """
  use Ecto.Migration

  def up do
    execute("""
    INSERT INTO dial_rules (id, tenant_id, target_type, target_id, pattern, action, name,
                            inserted_at, updated_at)
    SELECT gen_random_uuid(), t.id, 'tenant', NULL, '+.', 'allow', 'All outside numbers',
           now(), now()
    FROM tenants t
    WHERE NOT EXISTS (SELECT 1 FROM dial_rules r
                      WHERE r.tenant_id = t.id AND r.target_type = 'tenant' AND r.pattern = '+.')
    """)
  end

  def down do
    execute("""
    DELETE FROM dial_rules
    WHERE target_type = 'tenant' AND pattern = '+.' AND action = 'allow'
      AND name = 'All outside numbers'
    """)
  end
end
