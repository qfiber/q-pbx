defmodule QPBX.Repo.Migrations.FeatureCodes do
  @moduledoc "A tenant's own feature codes (only those changed from the defaults) (4-5)."
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    create table(:feature_codes, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :code, :string, null: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:feature_codes, [:tenant_id, :name])
    RLS.enable("feature_codes")
  end
end
