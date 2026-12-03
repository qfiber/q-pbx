defmodule QPBX.Core.RingGroup do
  @moduledoc """
  A ring group (`QPBX.Core.RingGroups`): members rung for one call, all at once (`all`), one
  after another in their order (`sequential`), or one after another starting with the next
  member each call (`round_robin`). `ring_seconds`: how long the group rings (`all`) or each
  member (the others; a member's own `ring_seconds` wins). Members are the tenant's extensions or outside numbers (E.164). When
  nobody answers, the call goes to the `no_answer` destination (`QPBX.Core.Destination`), or
  is refused. `number` (optional) makes the group callable from phones like an extension.
  """
  use Ecto.Schema
  import Ecto.Changeset
  alias QPBX.Core.{Destination, E164}

  @strategies ~w(all sequential round_robin)

  defmodule Member do
    @moduledoc "One member of a ring group: an extension, or an outside number."
    use Ecto.Schema
    import Ecto.Changeset

    @primary_key false
    embedded_schema do
      field :type, :string
      field :extension_id, :binary_id
      field :number, :string
      # Overrides the group's ring time for this member (one after another, taking turns).
      field :ring_seconds, :integer
    end

    def changeset(member, attrs) do
      member
      |> cast(attrs, [:type, :extension_id, :number, :ring_seconds], empty_values: [""])
      |> validate_inclusion(:type, ~w(extension external))
      |> validate_number(:ring_seconds, greater_than_or_equal_to: 5, less_than_or_equal_to: 300)
      |> then(fn cs ->
        case get_field(cs, :type) do
          "extension" ->
            cs |> validate_required([:extension_id]) |> put_change(:number, nil)

          "external" ->
            cs
            |> validate_required([:number])
            |> E164.validate(:number)
            |> put_change(:extension_id, nil)

          _ ->
            validate_required(cs, [:type])
        end
      end)
    end
  end

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "ring_groups" do
    field :tenant_id, :binary_id
    field :name, :string
    field :number, :string
    field :strategy, :string, default: "all"
    field :ring_seconds, :integer, default: 20
    # ringing, or music: the tenant's hold music while the group rings (ringing without one).
    field :caller_hears, :string, default: "ringing"
    embeds_many :members, Member, on_replace: :delete
    field :no_answer_type, :string
    field :no_answer_id, :binary_id
    field :no_answer_number, :string
    timestamps(type: :utc_datetime)
  end

  def strategies, do: @strategies

  def changeset(group, attrs) do
    # Members given are the whole list, in order (not merged with the saved ones).
    group =
      if Enum.any?(~w(members members_sort members_drop), &Map.has_key?(attrs, &1)) or
           Map.has_key?(attrs, :members),
         do: %{group | members: []},
         else: group

    group
    |> cast(
      attrs,
      [
        :name,
        :number,
        :strategy,
        :ring_seconds,
        :caller_hears,
        :no_answer_type,
        :no_answer_id,
        :no_answer_number
      ],
      empty_values: [""]
    )
    |> cast_embed(:members,
      with: &Member.changeset/2,
      sort_param: :members_sort,
      drop_param: :members_drop
    )
    |> validate_required([:name, :strategy, :ring_seconds])
    |> validate_length(:name, max: 80)
    |> validate_inclusion(:strategy, @strategies)
    |> validate_inclusion(:caller_hears, ~w(ringing music))
    |> validate_number(:ring_seconds, greater_than_or_equal_to: 5, less_than_or_equal_to: 300)
    |> validate_format(:number, ~r/\A[1-9]\d{1,5}\z/,
      message: "must be 2 to 6 digits, not starting with 0"
    )
    |> Destination.validate(group.tenant_id,
      type: :no_answer_type,
      id: :no_answer_id,
      number: :no_answer_number
    )
    |> unique_constraint(:name, name: :ring_groups_tenant_id_name_index)
    |> unique_constraint(:number, name: :ring_groups_tenant_id_number_index)
  end
end
