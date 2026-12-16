defmodule QPBX.Repo.Migrations.NoBuiltInCountry do
  use Ecto.Migration

  # The country, the new companies' time zone and the push gateway were built into the code (#70).
  # A server already in use keeps what it ran on, now as its own settings; a new one is asked.
  def up do
    alter table(:number_rules), do: add(:ring_tone, :string)

    alter table(:platform_settings) do
      add :default_timezone, :string
      add :default_locale, :string
    end

    execute """
    INSERT INTO number_rules
      (id, country_code, national_prefix, international_prefixes, special_numbers, inserted_at, updated_at)
    SELECT gen_random_uuid(), '972', '0', '{00,012,013,014,015,016,017,018,019}',
           '{1XX,*XXXX,1599XXXXXX,1700XXXXXX,180XXXXXXX}', now(), now()
    WHERE EXISTS (SELECT 1 FROM platform_admins)
      AND NOT EXISTS (SELECT 1 FROM number_rules WHERE tenant_id IS NULL)
    """

    execute """
    UPDATE platform_settings SET default_timezone = 'Asia/Jerusalem', default_locale = 'en'
    WHERE EXISTS (SELECT 1 FROM platform_admins)
    """

    execute """
    UPDATE platform_settings SET push_url = 'https://meow.qfiber.co.il/api/v1/push/notify'
    WHERE push_provider = 'gateway' AND push_url IS NULL
    """
  end

  def down do
    alter table(:platform_settings) do
      remove :default_timezone
      remove :default_locale
    end

    alter table(:number_rules), do: remove(:ring_tone)
  end
end
