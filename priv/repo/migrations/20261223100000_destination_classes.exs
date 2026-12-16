defmodule QPBX.Repo.Migrations.DestinationClasses do
  use Ecto.Migration

  # The kinds of numbers were four words in the code, each with its own limit columns on the plan
  # (#70). Now a list the platform edits; the four are its starting content, plans keep their
  # limits and what they allow.
  @keys ~w(local mobile international premium)
  @periods ~w(hour day month)

  def up do
    create table(:destination_classes, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :key, :string, null: false
      add :name, :string, null: false
      add :position, :integer, null: false, default: 0
      add :risky, :boolean, null: false, default: false
      add :in_new_plans, :boolean, null: false, default: false
      add :home, :boolean, null: false, default: false
      add :abroad, :boolean, null: false, default: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:destination_classes, [:key])
    create unique_index(:destination_classes, [:home], where: "home")
    create unique_index(:destination_classes, [:abroad], where: "abroad")

    execute """
    INSERT INTO destination_classes
      (id, key, name, position, risky, in_new_plans, home, abroad, inserted_at, updated_at)
    VALUES
      (gen_random_uuid(), 'local', 'Local', 1, false, true, true, false, now(), now()),
      (gen_random_uuid(), 'mobile', 'Mobile', 2, false, true, false, false, now(), now()),
      (gen_random_uuid(), 'international', 'International', 3, true, true, false, true, now(), now()),
      (gen_random_uuid(), 'premium', 'Premium', 4, true, false, false, false, now(), now())
    """

    # In use: not deletable.
    execute "ALTER TABLE number_classes ADD CONSTRAINT number_classes_class_fkey FOREIGN KEY (class) REFERENCES destination_classes (key)"

    execute "ALTER TABLE outbound_routes ADD CONSTRAINT outbound_routes_destination_class_fkey FOREIGN KEY (destination_class) REFERENCES destination_classes (key)"

    # An empty list meant these three; now it means none.
    execute "UPDATE plans SET allowed_destination_classes = '{local,mobile,international}' WHERE allowed_destination_classes = '{}'"

    alter table(:plans), do: add(:class_minutes, :map, null: false, default: %{})

    pairs = for c <- @keys, p <- @periods, do: "'minutes_#{c}_per_#{p}', minutes_#{c}_per_#{p}"

    execute "UPDATE plans SET class_minutes = jsonb_strip_nulls(jsonb_build_object(#{Enum.join(pairs, ", ")}))"

    alter table(:plans) do
      for c <- @keys, p <- @periods, do: remove(:"minutes_#{c}_per_#{p}")
    end
  end

  def down do
    alter table(:plans) do
      for c <- @keys, p <- @periods, do: add(:"minutes_#{c}_per_#{p}", :integer)
    end

    flush()

    sets =
      for c <- @keys,
          p <- @periods,
          do: "minutes_#{c}_per_#{p} = (class_minutes->>'minutes_#{c}_per_#{p}')::integer"

    execute "UPDATE plans SET #{Enum.join(sets, ", ")}"
    alter table(:plans), do: remove(:class_minutes)
    execute "ALTER TABLE outbound_routes DROP CONSTRAINT outbound_routes_destination_class_fkey"
    execute "ALTER TABLE number_classes DROP CONSTRAINT number_classes_class_fkey"
    drop table(:destination_classes)
  end
end
