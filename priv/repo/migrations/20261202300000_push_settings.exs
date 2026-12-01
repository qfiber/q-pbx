defmodule QPBX.Repo.Migrations.PushSettings do
  @moduledoc "Push (4-16): the installation's provider, the gateway's address and token, notification pushes."
  use Ecto.Migration

  def change do
    alter table(:platform_settings) do
      # "gateway" or "none" (nil: none).
      add :push_provider, :string
      # nil: the default gateway's address.
      add :push_url, :string
      add :push_token, :binary
      # Notification pushes (missed calls, voicemail, alerts): only once the gateway takes them.
      add :push_notifications, :boolean, null: false, default: false
    end
  end
end
