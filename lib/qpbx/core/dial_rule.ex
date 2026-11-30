defmodule QPBX.Core.DialRule do
  @moduledoc """
  An allow or block rule (`QPBX.Core.DialRules`): a pattern written the way people dial
  (`QPBX.Core.DialPattern`), for everyone (target "tenant"), a permission group or one
  extension, with an optional name shown when it decides a call.
  """
  use Ecto.Schema
  import Ecto.Changeset
  alias QPBX.Core.DialPattern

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
    timestamps(type: :utc_datetime)
  end

  def actions, do: @actions
  def targets, do: @targets

  @doc "`number_rule`: the tenant's, to check the pattern."
  def changeset(rule, attrs, number_rule) do
    rule
    |> cast(attrs, [:target_type, :target_id, :pattern, :action, :name], empty_values: [""])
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

  # Everyone: no target; a group or an extension: one is needed.
  defp target(cs) do
    case get_field(cs, :target_type) do
      "tenant" -> put_change(cs, :target_id, nil)
      _ -> validate_required(cs, [:target_id], message: "choose who it is for")
    end
  end
end
