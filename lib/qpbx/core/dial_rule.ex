defmodule QPBX.Core.DialRule do
  @moduledoc """
  An allow or block rule (`QPBX.Core.DialRules`): a pattern written the way people dial
  (`QPBX.Core.DialPattern`), for everyone (target "tenant"), a permission group or one
  extension, with an optional name shown when it decides a call.

  A rule may hold only while a time condition is open (`time_condition_id`, #88: outside its
  hours the rule is passed over, as if not there), and an allow rule may ask for a PIN (`pins`,
  each named for who uses it; the caller types one, and the audit log names it).
  """
  use Ecto.Schema
  import Ecto.Changeset
  alias QPBX.Core.{DialPattern, Pin}

  # shortcut: each PIN is an Argon2 check while the caller waits; past 20, a lookup by a keyed
  # hash instead.
  @most_pins 20

  defmodule PinEntry do
    @moduledoc "One PIN of a dial rule: who it is for, and its hash."
    use Ecto.Schema
    import Ecto.Changeset

    @primary_key {:id, :binary_id, autogenerate: true}
    embedded_schema do
      field :name, :string
      field :pin, :string, virtual: true, redact: true
      field :pin_hash, :string, redact: true
    end

    def changeset(entry, attrs) do
      entry
      |> cast(attrs, [:name, :pin], empty_values: [""])
      |> update_change(:name, &String.trim/1)
      |> validate_required([:name])
      |> validate_length(:name, max: 40)
      |> then(&if(get_field(&1, :pin_hash), do: &1, else: validate_required(&1, [:pin])))
      |> Pin.put_hash(:pin, :pin_hash)
    end
  end

  @actions ~w(allow block)
  @targets ~w(tenant group extension)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "dial_rules" do
    field :tenant_id, :binary_id
    field :target_type, :string, default: "tenant"
    field :target_id, :binary_id
    field :pattern, :string
    field :action, :string
    field :name, :string
    field :time_condition_id, :binary_id
    embeds_many :pins, PinEntry, on_replace: :delete
    timestamps(type: :utc_datetime)
  end

  def actions, do: @actions
  def targets, do: @targets

  @doc "`number_rule`: the tenant's, to check the pattern."
  def changeset(rule, attrs, number_rule) do
    rule
    |> cast(attrs, [:target_type, :target_id, :pattern, :action, :name, :time_condition_id],
      empty_values: [""]
    )
    |> cast_embed(:pins)
    |> validate_length(:pins, max: @most_pins)
    |> pins_check()
    |> update_change(:pattern, &DialPattern.normalize/1)
    |> update_change(:name, &String.trim/1)
    |> validate_required([:target_type, :pattern, :action])
    |> validate_inclusion(:action, @actions)
    |> validate_inclusion(:target_type, @targets)
    |> validate_length(:pattern, max: 40)
    |> validate_length(:name, max: 80)
    |> target()
    |> validate_change(:pattern, fn :pattern, p ->
      case DialPattern.compile(p, number_rule) do
        {:ok, _} -> []
        {:error, {msg, bindings}} -> [pattern: {msg, bindings}]
      end
    end)
    |> unique_constraint(:pattern,
      name: :dial_rules_tenant_id_target_type_target_id_pattern_index,
      message: "there is already a rule for this pattern here"
    )
  end

  # PINs let a call through: an allow rule's only; one name once.
  defp pins_check(cs) do
    pins = get_field(cs, :pins)

    cond do
      pins != [] and get_field(cs, :action) == "block" ->
        add_error(cs, :pins, "only a rule that allows asks for a PIN")

      Enum.uniq_by(pins, &String.downcase(&1.name || "")) != pins ->
        add_error(cs, :pins, "the same one twice")

      true ->
        cs
    end
  end

  # Everyone: no target; a group or an extension: one is needed.
  defp target(cs) do
    case get_field(cs, :target_type) do
      "tenant" -> put_change(cs, :target_id, nil)
      _ -> validate_required(cs, [:target_id], message: "choose who it is for")
    end
  end
end
