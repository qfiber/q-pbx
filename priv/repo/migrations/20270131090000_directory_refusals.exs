defmodule QPBX.Repo.Migrations.DirectoryRefusals do
  @moduledoc """
  On a cell (#9): how often the directory told an organization in the last hour that a name is
  taken, the platform's limit of it, and when the next comparison of names may start.
  """
  use Ecto.Migration

  def change do
    create table(:directory_refusals, primary_key: false) do
      add :organization_id, :binary_id, primary_key: true
      add :since, :utc_datetime, null: false
      add :count, :integer, null: false
    end

    alter table(:directory_membership) do
      add :reconcile_after, :utc_datetime
      add :reconcile_tries, :integer, null: false, default: 0
    end

    alter table(:platform_limits) do
      add :directory_taken_per_organization, :integer, null: false, default: 100
    end
  end
end
