defmodule QPBX.Core.Queue do
  @moduledoc """
  A call queue (`QPBX.Core.Queues`): callers wait hearing the hold music while the queue offers
  each to its agents (the tenant's extensions), by `strategy`:

    * `longest_idle`: the agent whose last queue call (or unanswered offer) is the oldest;
    * `round_robin`: the next agent in the list after the last one offered;
    * `ring_all`: every free agent at once;
    * `fewest_calls`: the agent who answered the fewest of the queue's calls today.

  One offer rings for `ring_seconds`; unanswered, the caller waits again and the next offer
  goes on. After a call an agent rests `wrapup_seconds`. A caller who waited
  `max_wait_seconds` (nil: no limit) goes to the `overflow` destination (`QPBX.Core.Destination`),
  or is refused. `target_seconds`: a call answered within it counts as answered in time in the
  reports (`QPBX.Telephony.QueueReports`). A waiting caller hears their position and estimated
  wait every `announce_seconds` (nil: never). `number` (optional) makes the queue callable from
  phones like an extension.
  """
  use Ecto.Schema
  import Ecto.Changeset
  alias QPBX.Core.Destination

  @strategies ~w(longest_idle round_robin ring_all fewest_calls)

  defmodule Member do
    @moduledoc "One agent of a queue: one of the tenant's extensions."
    use Ecto.Schema
    import Ecto.Changeset

    @primary_key false
    embedded_schema do
      field :extension_id, :binary_id
    end

    def changeset(member, attrs),
      do: member |> cast(attrs, [:extension_id]) |> validate_required([:extension_id])
  end

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "queues" do
    field :tenant_id, :binary_id
    field :name, :string
    field :number, :string
    field :strategy, :string, default: "longest_idle"
    embeds_many :members, Member, on_replace: :delete
    field :ring_seconds, :integer, default: 15
    field :max_wait_seconds, :integer, default: 300
    field :wrapup_seconds, :integer, default: 10
    field :target_seconds, :integer, default: 20
    field :announce_seconds, :integer
    field :overflow_type, :string
    field :overflow_id, :binary_id
    field :overflow_number, :string
    # One of the tenant's prompts for its waiting callers (nil: the company's hold music).
    field :hold_prompt_id, :binary_id
    timestamps(type: :utc_datetime)
  end

  def strategies, do: @strategies

  def changeset(queue, attrs) do
    # Members given are the whole list, in order (not merged with the saved ones).
    queue =
      if Enum.any?(~w(members members_sort members_drop), &Map.has_key?(attrs, &1)) or
           Map.has_key?(attrs, :members),
         do: %{queue | members: []},
         else: queue

    queue
    |> cast(
      attrs,
      [
        :name,
        :number,
        :strategy,
        :ring_seconds,
        :max_wait_seconds,
        :wrapup_seconds,
        :target_seconds,
        :announce_seconds,
        :hold_prompt_id,
        :overflow_type,
        :overflow_id,
        :overflow_number
      ],
      empty_values: [""]
    )
    |> cast_embed(:members,
      with: &Member.changeset/2,
      sort_param: :members_sort,
      drop_param: :members_drop
    )
    |> validate_required([:name, :strategy, :ring_seconds, :wrapup_seconds, :target_seconds])
    |> validate_length(:name, max: 80)
    |> validate_inclusion(:strategy, @strategies)
    |> validate_number(:ring_seconds, greater_than_or_equal_to: 5, less_than_or_equal_to: 120)
    |> validate_number(:max_wait_seconds,
      greater_than_or_equal_to: 10,
      less_than_or_equal_to: 7200
    )
    |> validate_number(:wrapup_seconds, greater_than_or_equal_to: 0, less_than_or_equal_to: 600)
    |> validate_number(:target_seconds, greater_than_or_equal_to: 1, less_than_or_equal_to: 3600)
    |> validate_number(:announce_seconds,
      greater_than_or_equal_to: 20,
      less_than_or_equal_to: 600
    )
    |> validate_change(:members, fn :members, members ->
      ids = for %{changes: %{extension_id: id}} <- members, do: id
      if length(ids) == length(Enum.uniq(ids)), do: [], else: [members: "has an agent twice"]
    end)
    |> QPBX.Core.Formats.validate_short_number(:number)
    |> Destination.validate(queue.tenant_id,
      type: :overflow_type,
      id: :overflow_id,
      number: :overflow_number
    )
    |> unique_constraint(:name, name: :queues_tenant_id_name_index)
    |> unique_constraint(:number, name: :queues_tenant_id_number_index)
  end
end
