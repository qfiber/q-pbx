defmodule QPBX.Repo.Migrations.PlatformNumberRuleReadable do
  @moduledoc """
  The platform's number rule (`tenant_id` NULL: the country, its prefixes) is readable inside
  a tenant's transaction, as a company without its own rule follows it (its emergency numbers
  among them); writing stays limited to the tenant's own row.
  """
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def up do
    execute("DROP POLICY tenant_isolation ON number_rules")

    execute(
      "CREATE POLICY tenant_isolation ON number_rules USING (tenant_id IS NULL OR #{RLS.check()}) WITH CHECK (#{RLS.check()})"
    )
  end

  def down do
    execute("DROP POLICY tenant_isolation ON number_rules")

    execute(
      "CREATE POLICY tenant_isolation ON number_rules USING (#{RLS.check()}) WITH CHECK (#{RLS.check()})"
    )
  end
end
