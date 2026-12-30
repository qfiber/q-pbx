defmodule QPBX.Repo.Migrations.AlertsToldAt do
  @moduledoc "When people were last told of an alert at each severity, and at which it was acknowledged."
  use Ecto.Migration

  def change do
    alter table(:alerts) do
      add :told_at, :map, null: false, default: %{}
      add :acknowledged_as, :string
    end

    execute open_ones(), ""
  end

  # Those open now were told as they are: none is told again, and each is told to be over.
  def open_ones do
    """
    UPDATE alerts SET
      told_at = jsonb_build_object(severity, floor(extract(epoch FROM coalesce(notified_at, inserted_at)))),
      acknowledged_as = CASE WHEN state = 'acknowledged' THEN severity END
    WHERE state <> 'resolved'
    """
  end
end
