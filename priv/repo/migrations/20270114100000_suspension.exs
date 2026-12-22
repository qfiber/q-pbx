defmodule QPBX.Repo.Migrations.Suspension do
  use Ecto.Migration

  def change do
    alter table(:tenants), do: add(:suspended_at, :utc_datetime)
    alter table(:resellers), do: add(:suspended_at, :utc_datetime)
  end
end
