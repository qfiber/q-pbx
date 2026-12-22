defmodule QPBX.Repo.Migrations.TenantDomain do
  use Ecto.Migration

  # A company's own domain (docs/RESELLERS.md, Addresses). Kamailio knows it as the company's
  # ("domains", as the default one) and finds the default domain, the digest realm, under
  # "alias:<domain>".
  def change do
    alter table(:tenants), do: add(:custom_domain, :string)
    create unique_index(:tenants, [:custom_domain])

    execute(
      """
      CREATE OR REPLACE VIEW kamailio.domains AS
        SELECT t.sip_domain AS key_name, 0 AS key_type, 0 AS value_type,
               t.id::text AS key_value, 0 AS expires
          FROM public.tenants t
        UNION ALL
        SELECT t.custom_domain, 0, 0, t.id::text, 0
          FROM public.tenants t WHERE t.custom_domain IS NOT NULL
        UNION ALL
        SELECT ('alias:' || t.custom_domain)::varchar(255), 0, 0, t.sip_domain, 0
          FROM public.tenants t WHERE t.custom_domain IS NOT NULL
      """,
      """
      CREATE OR REPLACE VIEW kamailio.domains AS
        SELECT t.sip_domain AS key_name, 0 AS key_type, 0 AS value_type,
               t.id::text AS key_value, 0 AS expires
          FROM public.tenants t
      """
    )
  end
end
