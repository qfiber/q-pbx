defmodule QPBX.Repo.Migrations.SpecialNumbers do
  use Ecto.Migration

  # Numbers sent to the carrier as dialled (service numbers, star numbers, 1-800...): patterns
  # of digits, X for any digit, and * or #. Israel's are set on its rules already stored.
  def change do
    alter table(:number_rules) do
      add :special_numbers, {:array, :string}, null: false, default: []
    end

    execute(
      "UPDATE number_rules SET special_numbers = '{1XX,*XXXX,1599XXXXXX,1700XXXXXX,180XXXXXXX}' WHERE country_code = '972'",
      ""
    )
  end
end
