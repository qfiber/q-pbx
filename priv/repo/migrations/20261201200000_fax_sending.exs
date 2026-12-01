defmodule QPBX.Repo.Migrations.FaxSending do
  @moduledoc "Fax sending (4-13): retries per fax box, sent faxes' fields, a monthly page limit."
  use Ecto.Migration

  def change do
    alter table(:fax_boxes) do
      add :retry_attempts, :integer, null: false, default: 3
      add :retry_minutes, :integer, null: false, default: 5
    end

    alter table(:faxes) do
      # Sending: tries made so far, the original document (stored encrypted), its name, and who
      # sent it (the report goes to that address).
      add :attempts, :integer, null: false, default: 0
      add :original_key, :string
      add :filename, :string
      add :sent_by, :string
      add :report_email, :string
    end

    alter table(:plans) do
      # nil: no limit.
      add :fax_pages_per_month, :integer
    end
  end
end
