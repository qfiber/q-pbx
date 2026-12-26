defmodule QPBX.Repo.Migrations.PlanUsersAndKeys do
  @moduledoc """
  A plan limits a company's users and API keys. Present plans get the defaults, or as many as their
  largest company has already.
  """
  use Ecto.Migration

  def up do
    alter table(:plans) do
      add :max_users, :integer, default: 1000
      add :max_api_keys, :integer, default: 100
    end

    for {limit, table} <- [max_users: "users", max_api_keys: "api_keys"] do
      execute """
      update plans p set #{limit} = greatest(p.#{limit}, (
        select max(n) from (
          select count(*) n from #{table} x join tenants t on t.id = x.tenant_id
          where t.plan_id = p.id group by t.id) c))
      """
    end
  end

  def down do
    alter table(:plans) do
      remove :max_users
      remove :max_api_keys
    end
  end
end
