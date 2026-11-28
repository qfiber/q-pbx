defmodule QPBX.Repo.Migrations.RecoveryCodes do
  @moduledoc "Single-use 2FA recovery codes (their SHA-256), for a lost phone."
  use Ecto.Migration

  def change do
    for table <- [:users, :platform_admins] do
      alter table(table) do
        add :recovery_codes, {:array, :string}, null: false, default: []
      end
    end
  end
end
