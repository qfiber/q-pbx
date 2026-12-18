defmodule QPBX.Repo.Migrations.OutsidePrefix do
  @moduledoc "A company's outside-line prefix (#87): none by default; whether numbers need it."
  use Ecto.Migration

  def change do
    alter table(:call_settings) do
      add :outside_prefix, :string
      add :outside_prefix_only, :boolean, null: false, default: false
    end
  end
end
