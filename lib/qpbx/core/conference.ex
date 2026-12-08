defmodule QPBX.Core.Conference do
  @moduledoc """
  A conference room (`QPBX.Core.Conferences`). Callers reach it by its `number` (optional, from
  the tenant's phones like an extension) or as a destination. `pin`: asked of everyone when set;
  `moderator_pin`: a caller who types it joins as moderator. Both are stored hashed (`QPBX.Core.Pin`);
  a PIN left out keeps the saved one, `remove_pin`/`remove_moderator_pin` drop it. With
  `wait_for_moderator`, participants wait until a moderator joins (it needs a moderator PIN).
  """
  use Ecto.Schema
  import Ecto.Changeset
  alias QPBX.Core.{Formats, Pin}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "conferences" do
    field :tenant_id, :binary_id
    field :name, :string
    field :number, :string
    field :pin, :string, virtual: true, redact: true
    field :pin_hash, :string, redact: true
    field :moderator_pin, :string, virtual: true, redact: true
    field :moderator_pin_hash, :string, redact: true
    field :remove_pin, :boolean, virtual: true, default: false
    field :remove_moderator_pin, :boolean, virtual: true, default: false
    field :wait_for_moderator, :boolean, default: false
    timestamps(type: :utc_datetime)
  end

  def changeset(room, attrs) do
    room
    |> cast(
      attrs,
      ~w(name number pin moderator_pin remove_pin remove_moderator_pin wait_for_moderator)a,
      empty_values: [""]
    )
    |> validate_required([:name])
    |> validate_length(:name, max: 80)
    |> Formats.validate_short_number(:number)
    |> drop_pin(:remove_pin, :pin_hash)
    |> drop_pin(:remove_moderator_pin, :moderator_pin_hash)
    |> different_pins()
    |> Pin.put_hash(:pin, :pin_hash)
    |> Pin.put_hash(:moderator_pin, :moderator_pin_hash)
    |> moderator_needed()
    |> unique_constraint(:name, name: :conferences_tenant_id_name_index)
    |> unique_constraint(:number, name: :conferences_tenant_id_number_index)
  end

  defp drop_pin(cs, flag, hash_field),
    do: if(get_change(cs, flag), do: put_change(cs, hash_field, nil), else: cs)

  # The PIN typed decides the role, so the two must differ (a new one against the other, typed
  # with it or saved).
  defp different_pins(cs) do
    p = get_change(cs, :pin)
    m = get_change(cs, :moderator_pin)

    same =
      cond do
        p && m -> p == m
        p -> saved?(cs, :moderator_pin_hash, p)
        m -> saved?(cs, :pin_hash, m)
        true -> false
      end

    if same, do: add_error(cs, :moderator_pin, "must differ from the participants' PIN"), else: cs
  end

  defp saved?(cs, field, pin) do
    hash = get_field(cs, field)
    hash != nil and Pin.ok?(hash, pin)
  end

  defp moderator_needed(cs) do
    if get_field(cs, :wait_for_moderator) and is_nil(get_field(cs, :moderator_pin_hash)) and
         is_nil(get_change(cs, :moderator_pin)),
       do: add_error(cs, :wait_for_moderator, "needs a moderator PIN"),
       else: cs
  end
end
