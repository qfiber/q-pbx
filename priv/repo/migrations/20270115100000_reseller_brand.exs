defmodule QPBX.Repo.Migrations.ResellerBrand do
  use Ecto.Migration

  # A reseller's brand, portal address and mail server (docs/RESELLERS.md, the onboarding
  # wizard). Each field empty means the platform's.
  def change do
    alter table(:resellers) do
      add :product_name, :string
      add :support_email, :string
      add :support_url, :string
      add :logo_light, :string
      add :logo_dark, :string
      add :portal_domain, :string
      add :smtp_host, :string
      add :smtp_port, :integer
      add :smtp_username, :string
      add :smtp_password, :binary
      add :mail_from, :string
      add :onboarded_at, :utc_datetime
    end

    create unique_index(:resellers, [:portal_domain])
  end
end
