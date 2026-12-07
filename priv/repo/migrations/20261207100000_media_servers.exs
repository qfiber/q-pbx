defmodule QPBX.Repo.Migrations.MediaServers do
  use Ecto.Migration

  # The media servers (FreeSWITCH) the app drives, kept equal to its configuration at start-up
  # (QPBX.Telephony.Media.sync/0), and whether one is drained (no new calls). Kamailio sends new
  # calls to them as dispatcher set 0 (trunks' sets are their edge ids, from 1): by call load
  # (duid), a drained one disabled (flags 4).
  def up do
    create table(:media_servers, primary_key: false) do
      add :host, :string, primary_key: true
      add :draining, :boolean, null: false, default: false
      timestamps(type: :utc_datetime_usec)
    end

    execute """
    CREATE OR REPLACE VIEW kamailio.dispatcher AS
      SELECT row_number() OVER (ORDER BY a.inserted_at, a.id)::integer AS id,
             t.edge_id AS setid,
             #{uri("a")} AS destination,
             0 AS flags,
             100 - a.priority AS priority,
             'weight=' || a.weight || ';trunk=' || t.id || coalesce(';tenant=' || t.tenant_id, '')
               || ';edge=' || t.edge_id AS attrs,
             t.name AS description
        FROM public.trunk_addresses a JOIN public.trunks t ON t.id = a.trunk_id
       WHERE t.enabled AND t.auth_mode = 'ip'
      UNION ALL
      SELECT (1000000000 + row_number() OVER (ORDER BY m.host))::integer,
             0,
             'sip:' || m.host || ':5080',
             CASE WHEN m.draining THEN 4 ELSE 0 END,
             0,
             'duid=' || m.host,
             'media'::varchar(255)
        FROM public.media_servers m
    """
  end

  def down do
    execute """
    CREATE OR REPLACE VIEW kamailio.dispatcher AS
      SELECT row_number() OVER (ORDER BY a.inserted_at, a.id)::integer AS id,
             t.edge_id AS setid,
             #{uri("a")} AS destination,
             0 AS flags,
             100 - a.priority AS priority,
             'weight=' || a.weight || ';trunk=' || t.id || coalesce(';tenant=' || t.tenant_id, '')
               || ';edge=' || t.edge_id AS attrs,
             t.name AS description
        FROM public.trunk_addresses a JOIN public.trunks t ON t.id = a.trunk_id
       WHERE t.enabled AND t.auth_mode = 'ip'
    """

    drop table(:media_servers)
  end

  defp uri(a) do
    "'sip:' || CASE WHEN #{a}.host LIKE '%:%' THEN '[' || #{a}.host || ']' ELSE #{a}.host END || ':' || #{a}.port " <>
      "|| CASE #{a}.transport WHEN 'udp' THEN '' ELSE ';transport=' || #{a}.transport END"
  end
end
