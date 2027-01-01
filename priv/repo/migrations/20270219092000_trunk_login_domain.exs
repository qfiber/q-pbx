defmodule QPBX.Repo.Migrations.TrunkLoginDomain do
  use Ecto.Migration

  # auth_username: a registration trunk's login, when it is not its user; domain: its SIP domain, when that is not its first
  # address (#116).
  def change do
    alter table(:trunks) do
      add :auth_username, :string
      add :domain, :string
    end
  end
end
