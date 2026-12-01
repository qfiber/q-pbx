defmodule QPBX.Repo.Migrations.ExtensionCallTypes do
  @moduledoc "An extension's call type (4-14): audio, fax (every call received as a fax) or mixed."
  use Ecto.Migration

  def change do
    alter table(:extensions) do
      add :call_type, :string, null: false, default: "audio"
      # Where its faxes go; a deleted box makes the extension ring as audio again.
      add :fax_box_id, references(:fax_boxes, type: :binary_id, on_delete: :nilify_all)
    end
  end
end
