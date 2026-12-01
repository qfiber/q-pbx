defmodule QPBX.Core.InboundRule do
  @moduledoc """
  Who may call in (`QPBX.Core.InboundRules`): for the whole company (`did_id` nil) or one of
  its numbers, callers matching a pattern written the way people dial (`QPBX.Core.DialPattern`),
  private callers (no caller ID or withheld) or everyone else, are allowed, blocked, or sent to
  a destination (`QPBX.Core.Destination`).
  """
  use Ecto.Schema
  import Ecto.Changeset
  alias QPBX.Core.DialPattern

  @matches ~w(number private everyone)
  @actions ~w(allow block send)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "inbound_rules" do
    field :tenant_id, :binary_id
    field :did_id, :binary_id
    field :match, :string, default: "number"
    field :pattern, :string
    field :action, :string
    field :destination_type, :string
    field :destination_id, :binary_id
    field :destination_number, :string
    field :name, :string
    timestamps(type: :utc_datetime)
  end

  def matches, do: @matches
  def actions, do: @actions

  @doc "`number_rule`: the tenant's, to check the pattern."
  def changeset(rule, attrs, number_rule) do
    rule
    |> cast(
      attrs,
      ~w(did_id match pattern action destination_type destination_id destination_number name)a,
      empty_values: [""]
    )
    |> update_change(:pattern, &DialPattern.normalize/1)
    |> update_change(:name, &String.trim/1)
    |> validate_required([:match, :action])
    |> validate_inclusion(:match, @matches)
    |> validate_inclusion(:action, @actions)
    |> validate_length(:name, max: 80)
    |> pattern(number_rule)
    |> destination()
    |> unique_constraint(:pattern,
      name: :inbound_rules_tenant_id_did_id_match_pattern_index,
      message: "there is already a rule for these callers here"
    )
  end

  defp pattern(cs, number_rule) do
    if get_field(cs, :match) == "number" do
      cs
      |> validate_required([:pattern], message: "enter a pattern")
      |> validate_length(:pattern, max: 40)
      |> validate_change(:pattern, &compiles(&1, &2, number_rule))
    else
      put_change(cs, :pattern, nil)
    end
  end

  defp compiles(:pattern, p, number_rule) do
    case DialPattern.compile(p, number_rule) do
      {:ok, _} -> []
      {:error, {msg, bindings}} -> [pattern: {msg, bindings}]
    end
  end

  # Only "send" has a destination (checked against the tenant by InboundRules).
  defp destination(cs) do
    if get_field(cs, :action) == "send" do
      validate_required(cs, [:destination_type], message: "choose where the calls go")
    else
      cs
      |> put_change(:destination_type, nil)
      |> put_change(:destination_id, nil)
      |> put_change(:destination_number, nil)
    end
  end
end
