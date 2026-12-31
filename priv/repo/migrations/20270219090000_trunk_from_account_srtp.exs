defmodule QPBX.Repo.Migrations.TrunkFromAccountSrtp do
  use Ecto.Migration

  # from_account: a registration trunk names its account in From, the caller ID in
  # P-Asserted-Identity (#16). srtp: calls to the carrier require encrypted audio (#106).
  def change do
    alter table(:trunks) do
      add :from_account, :boolean, null: false, default: false
      add :srtp, :boolean, null: false, default: false
    end
  end
end
