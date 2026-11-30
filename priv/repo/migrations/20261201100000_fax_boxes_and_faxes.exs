defmodule QPBX.Repo.Migrations.FaxBoxesAndFaxes do
  @moduledoc "Fax receiving (4-12): fax boxes (Core, a destination) and the faxes they get (Fax)."
  use Ecto.Migration
  alias QPBX.Repo.RLS

  def change do
    create table(:fax_boxes, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :email_recipients, {:array, :string}, null: false, default: []
      # Users who see the box's faxes besides the tenant's admins.
      add :user_ids, {:array, :binary_id}, null: false, default: []
      # nil: kept until removed (or the plan's fax storage is full: oldest first).
      add :retention_days, :integer
      timestamps(type: :utc_datetime)
    end

    create unique_index(:fax_boxes, [:tenant_id, :name])
    RLS.enable("fax_boxes")

    create table(:faxes, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      add :fax_box_id, references(:fax_boxes, type: :binary_id, on_delete: :nilify_all)
      add :direction, :string, null: false, default: "in"
      # "received" or "failed".
      add :status, :string, null: false
      add :remote_number, :string
      # The sender's fax station id (CSID), as its machine reports it.
      add :remote_station, :string
      add :local_number, :string
      add :pages, :integer, null: false, default: 0
      add :duration, :integer
      add :result_code, :string
      add :result_text, :string
      add :ecm, :boolean
      # The PDF in storage (area "faxes", encrypted); nil when nothing was received.
      add :storage_key, :string
      add :size, :integer
      add :call_id, :binary_id
      add :received_at, :utc_datetime, null: false
      timestamps(type: :utc_datetime)
    end

    create index(:faxes, [:tenant_id, :received_at])
    create index(:faxes, [:fax_box_id])
    RLS.enable("faxes")
  end
end
