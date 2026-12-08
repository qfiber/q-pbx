defmodule QPBX.Repo.Migrations.PowWithCaptcha do
  use Ecto.Migration

  # Proof of work as well as an outside captcha on the sign-in pages, when the platform asks.
  def change do
    alter table(:platform_settings) do
      add :pow_with_captcha, :boolean, null: false, default: false
    end
  end
end
