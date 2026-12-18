defmodule QPBX.Repo.Migrations.Welcome do
  use Ecto.Migration

  def change do
    alter table(:platform_admins) do
      add :terms_version, :integer
      add :terms_accepted_at, :utc_datetime
    end

    alter table(:platform_settings) do
      add :welcome_finished_at, :utc_datetime
    end
  end
end
