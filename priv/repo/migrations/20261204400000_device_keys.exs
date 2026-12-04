defmodule QPBX.Repo.Migrations.DeviceKeys do
  use Ecto.Migration

  # A provisioned phone's programmable keys (BLF), and whether Q-PBX manages them at all: a
  # device whose keys were never set keeps whatever is on the phone.
  def change do
    alter table(:devices) do
      add :keys, :jsonb, null: false, default: "[]"
      add :keys_managed, :boolean, null: false, default: false
    end
  end
end
