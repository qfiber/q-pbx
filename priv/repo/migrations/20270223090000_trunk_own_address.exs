defmodule QPBX.Repo.Migrations.TrunkOwnAddress do
  use Ecto.Migration

  # own_address: this server's address as the trunk's carrier reaches it, when neither the public nor the private one does (#128).
  # Kamailio reads it beside the trunk: 'own:<edge id>'.
  def up do
    alter table(:trunks) do
      add :own_address, :string
    end

    flush()
    view("UNION ALL
      SELECT 'own:' || t.edge_id, 0, 0, t.own_address, 0
        FROM public.trunks t
       WHERE t.enabled AND t.own_address IS NOT NULL")
  end

  def down do
    view("")

    alter table(:trunks) do
      remove :own_address
    end
  end

  # As in 20261127132605, and what `own` adds.
  defp view(own) do
    execute """
    CREATE OR REPLACE VIEW kamailio.trunks AS
      SELECT t.edge_id::text AS key_name, 0 AS key_type, 0 AS value_type,
             t.id || ';' || coalesce(t.tenant_id::text, '') || ';' || t.auth_mode || ';'
               || CASE t.auth_mode WHEN 'registration' THEN coalesce(
                    (SELECT 'sip:' || CASE WHEN a.host LIKE '%:%' THEN '[' || a.host || ']' ELSE a.host END || ':' || a.port
                            || CASE a.transport WHEN 'udp' THEN '' ELSE ';transport=' || a.transport END
                       FROM public.trunk_addresses a WHERE a.trunk_id = t.id
                      ORDER BY a.priority, a.inserted_at LIMIT 1), '') ELSE '' END AS key_value,
             0 AS expires
        FROM public.trunks t
       WHERE t.enabled
      UNION ALL
      SELECT 'reg:' || t.id, 0, 0, t.edge_id::text, 0
        FROM public.trunks t
       WHERE t.enabled AND t.auth_mode = 'registration'
      #{own}
    """
  end
end
