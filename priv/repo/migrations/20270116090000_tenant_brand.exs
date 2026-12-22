defmodule QPBX.Repo.Migrations.TenantBrand do
  use Ecto.Migration

  # A company's own brand (the plan's `branding` feature); empty: its reseller's or the platform's.
  def change do
    alter table(:tenants) do
      add :product_name, :string
      add :support_email, :string
      add :support_url, :string
      add :logo_light, :string
      add :logo_dark, :string
    end
  end
end
