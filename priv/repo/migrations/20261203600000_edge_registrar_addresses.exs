defmodule QPBX.Repo.Migrations.EdgeRegistrarAddresses do
  use Ecto.Migration

  # A registration trunk's carrier is recognised by the R-URI user (the trunk id) and by its
  # source address: one of the trunk's addresses, host names resolved by the app
  # (QPBX.Edge.Registrations). They join the permissions "address" view, one group per trunk
  # (1000 + edge id), next to group 1 (platform) and group 2 (tenant office IPs, tag = tenant).
  def up do
    create table(:edge_registrar_addresses, primary_key: false) do
      add :edge_id, references(:trunks, column: :edge_id, type: :integer, on_delete: :delete_all),
        primary_key: true

      add :ip, :string, primary_key: true
    end

    execute """
    CREATE OR REPLACE VIEW kamailio.address AS
      SELECT row_number() OVER (ORDER BY a.ord, a.at, a.key)::integer AS id,
             a.grp, a.ip_addr, a.mask, a.port, a.tag
        FROM (
          SELECT 0 AS ord, e.inserted_at AS at, e.id::text AS key,
                 CASE e.level WHEN 'platform' THEN 1 ELSE 2 END AS grp,
                 split_part(e.cidr, '/', 1)::varchar AS ip_addr,
                 coalesce(nullif(split_part(e.cidr, '/', 2), '')::integer,
                          CASE e.family WHEN 'v6' THEN 128 ELSE 32 END) AS mask,
                 0 AS port,
                 coalesce(e.tenant_id::text, '')::varchar AS tag
            FROM public.firewall_entries e
           WHERE e.kind = 'allow' AND e.scope IN ('sip', 'all')
             AND (e.expires_at IS NULL OR e.expires_at > now())
          UNION ALL
          SELECT 1, NULL, r.edge_id || '|' || r.ip,
                 1000 + r.edge_id,
                 r.ip::varchar,
                 CASE WHEN r.ip LIKE '%:%' THEN 128 ELSE 32 END,
                 0,
                 ''::varchar
            FROM public.edge_registrar_addresses r
            JOIN public.trunks t ON t.edge_id = r.edge_id
           WHERE t.enabled AND t.auth_mode = 'registration'
        ) a
    """

    if role = System.get_env("QPBX_DB_KAMAILIO_ROLE") do
      true = Regex.match?(~r/\A[a-z_][a-z0-9_]{0,62}\z/, role)
      execute "GRANT SELECT ON kamailio.address TO #{role}"
    end
  end

  def down do
    execute """
    CREATE OR REPLACE VIEW kamailio.address AS
      SELECT row_number() OVER (ORDER BY e.inserted_at, e.id)::integer AS id,
             CASE e.level WHEN 'platform' THEN 1 ELSE 2 END AS grp,
             split_part(e.cidr, '/', 1)::varchar AS ip_addr,
             coalesce(nullif(split_part(e.cidr, '/', 2), '')::integer,
                      CASE e.family WHEN 'v6' THEN 128 ELSE 32 END) AS mask,
             0 AS port,
             coalesce(e.tenant_id::text, '')::varchar AS tag
        FROM public.firewall_entries e
       WHERE e.kind = 'allow' AND e.scope IN ('sip', 'all')
         AND (e.expires_at IS NULL OR e.expires_at > now())
    """

    drop table(:edge_registrar_addresses)
  end
end
