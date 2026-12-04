defmodule QPBX.Repo.Migrations.KamailioLocation do
  use Ecto.Migration

  # Kamailio keeps phone registrations here too (usrloc db_mode 1, write-through) and loads
  # them at start, so a restart no longer leaves phones unreachable until they register again.
  # Kamailio 6.0's table, at its version 9. The one table Kamailio writes.
  def up do
    execute """
    CREATE TABLE kamailio.location (
      id serial PRIMARY KEY,
      ruid varchar(64) NOT NULL DEFAULT '',
      username varchar(64) NOT NULL DEFAULT '',
      domain varchar(64) DEFAULT NULL,
      contact varchar(512) NOT NULL DEFAULT '',
      received varchar(128) DEFAULT NULL,
      path varchar(512) DEFAULT NULL,
      expires timestamp NOT NULL DEFAULT '2030-05-28 21:32:15',
      q real NOT NULL DEFAULT 1.0,
      callid varchar(255) NOT NULL DEFAULT 'Default-Call-ID',
      cseq integer NOT NULL DEFAULT 1,
      last_modified timestamp NOT NULL DEFAULT '2000-01-01 00:00:01',
      flags integer NOT NULL DEFAULT 0,
      cflags integer NOT NULL DEFAULT 0,
      user_agent varchar(255) NOT NULL DEFAULT '',
      socket varchar(64) DEFAULT NULL,
      methods integer DEFAULT NULL,
      instance varchar(255) DEFAULT NULL,
      reg_id integer NOT NULL DEFAULT 0,
      server_id integer NOT NULL DEFAULT 0,
      connection_id integer NOT NULL DEFAULT 0,
      keepalive integer NOT NULL DEFAULT 0,
      partition integer NOT NULL DEFAULT 0,
      CONSTRAINT location_ruid_idx UNIQUE (ruid)
    )
    """

    execute "CREATE INDEX location_account_contact_idx ON kamailio.location (username, domain, contact)"
    execute "CREATE INDEX location_expires_idx ON kamailio.location (expires)"
    execute "CREATE INDEX location_connection_idx ON kamailio.location (server_id, connection_id)"

    execute """
    CREATE OR REPLACE VIEW kamailio.version AS
      SELECT * FROM (VALUES ('dispatcher', 4), ('uacreg', 5), ('address', 6), ('location', 9))
        v(table_name, table_version)
    """

    if role = System.get_env("QPBX_DB_KAMAILIO_ROLE") do
      true = Regex.match?(~r/\A[a-z_][a-z0-9_]{0,62}\z/, role)
      execute "GRANT SELECT, INSERT, UPDATE, DELETE ON kamailio.location TO #{role}"
      execute "GRANT USAGE ON SEQUENCE kamailio.location_id_seq TO #{role}"
    end
  end

  def down do
    execute """
    CREATE OR REPLACE VIEW kamailio.version AS
      SELECT * FROM (VALUES ('dispatcher', 4), ('uacreg', 5), ('address', 6))
        v(table_name, table_version)
    """

    execute "DROP TABLE kamailio.location"
  end
end
