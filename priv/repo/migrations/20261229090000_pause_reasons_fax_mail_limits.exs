defmodule QPBX.Repo.Migrations.PauseReasonsFaxMailLimits do
  @moduledoc "A company's own pause reasons, and its limits on faxes by email (#71)."
  use Ecto.Migration

  def change do
    alter table(:call_settings) do
      add :pause_reasons, {:array, :string},
        null: false,
        default: ~w(break lunch meeting training other)

      add :fax_mail_sender_per_hour, :integer, null: false, default: 30
      add :fax_mail_box_per_hour, :integer, null: false, default: 100
    end
  end
end
