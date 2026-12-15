defmodule QPBX.Repo.Migrations.VoiceAgents do
  @moduledoc "AI voice agents (#68): a SIP address calls can be sent to, and where they go without it."
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    create table(:voice_agents, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :sip_user, :string, null: false
      add :host, :string, null: false
      # Empty: the transport's usual one.
      add :port, :integer
      add :transport, :string, null: false, default: "tls"
      add :srtp, :boolean, null: false, default: true
      add :username, :string
      add :password, :binary
      add :answer_seconds, :integer, null: false, default: 15
      add :fallback_type, :string
      add :fallback_id, :binary_id
      add :fallback_number, :string
      timestamps(type: :utc_datetime)
    end

    create unique_index(:voice_agents, [:tenant_id, :name])
    RLS.enable("voice_agents")
  end
end
