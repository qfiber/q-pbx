defmodule QPBX.Repo.Migrations.DirectoryAccounts do
  use Ecto.Migration

  def change do
    for table <- [:resellers, :reseller_admins, :platform_admins] do
      alter table(table) do
        add :from_directory, :boolean, null: false, default: false
      end
    end
  end
end
