defmodule QPBX.Repo.Migrations.MovedCompany do
  @moduledoc """
  A moved company in its new cell and what stays of it in the old one (#10, M-4): where its phones find their settings, how long the
  old cell keeps its copy, and what Kamailio does with phones that still register there.
  """
  use Ecto.Migration

  @domains """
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
  """

  def change do
    alter table(:tenants), do: add(:moved_address, :string)

    alter table(:directory_moves) do
      # The old cell's copy goes now, not after `move_keep_days`; it went.
      add :remove_asked, :boolean, null: false, default: false
      add :removed_at, :utc_datetime
    end

    alter table(:moves) do
      # In the old cell: remove its copy.
      add :remove, :boolean, null: false, default: false
      # In the new cell: calls recorded in the old one until then are here.
      add :late_until, :utc_datetime
    end

    # What a cell removes of a company leaves its entries here: back again, they come under new ids.
    execute(
      "ALTER TABLE audit_logs ALTER COLUMN id SET DEFAULT gen_random_uuid()",
      "ALTER TABLE audit_logs ALTER COLUMN id DROP DEFAULT"
    )

    alter table(:platform_limits), do: add(:move_keep_days, :integer, null: false, default: 7)

    # "moving:<domain>": "out" while it prepares to leave (its phones register every minute), "gone" once it is in another cell.
    execute(
      """
      #{@domains}
        UNION ALL
        SELECT ('moving:' || t.sip_domain)::varchar(255), 0, 0,
               CASE WHEN t.moved_to IS NULL THEN 'out' ELSE 'gone' END, 0
          FROM public.tenants t
         WHERE t.moved_to IS NOT NULL
            OR EXISTS (SELECT FROM public.moves m WHERE m.organization_id = t.id AND m.role = 'out')
      """,
      @domains
    )
  end
end
