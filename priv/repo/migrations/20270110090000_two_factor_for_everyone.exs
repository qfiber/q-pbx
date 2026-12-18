defmodule QPBX.Repo.Migrations.TwoFactorForEveryone do
  @moduledoc """
  Every account now has a second factor: sessions of users signed in without one end, so they
  set it up at their next sign-in. Passkey challenges are spent here, once each, on any server.
  """
  use Ecto.Migration

  def change do
    create table(:passkey_challenges_used, primary_key: false) do
      add :bytes, :binary, primary_key: true
      add :used_at, :utc_datetime, null: false
    end

    create index(:passkey_challenges_used, [:used_at])

    execute """
            DELETE FROM user_sessions s
            USING users u
            WHERE s.account_type = 'user' AND s.account_id = u.id AND u.totp_secret IS NULL
              AND NOT EXISTS (SELECT 1 FROM passkeys p WHERE p.user_id = u.id)
            """,
            ""
  end
end
