defmodule QPBX.Core.Ivr do
  @moduledoc """
  An IVR menu (`QPBX.Core.Ivrs`): a greeting (`prompt_id`, one of the tenant's prompts, or
  `system_prompt`, a system prompt's path; `QPBX.Telephony` plays only the offered ones),
  `options` (a key `0`-`9`, `*` or `#` to a destination, `QPBX.Core.Destination`; another IVR
  makes a nested menu, which replays itself on a wrong key), and `direct_dial` (callers may
  type an extension's number). Nothing pressed for `timeout_seconds` plays the greeting again;
  a key with no option plays the wrong-key message (`invalid_prompt_id` or
  `invalid_system_prompt`, else "that was an invalid entry") and the greeting again; the menu
  plays up to `attempts` times in all, then the call goes to the `timeout_*` or `invalid_*`
  destination, or ends with goodbye. `connect_with`: what the caller hears while the call is
  connected onward, `ring` or `music` (the tenant's hold music, `QPBX.Telephony`).
  """
  use Ecto.Schema
  import Ecto.Changeset
  alias QPBX.Core.Destination

  @keys ~w(1 2 3 4 5 6 7 8 9 0 * #)

  defmodule Option do
    @moduledoc "A key and where it sends the call."
    use Ecto.Schema
    import Ecto.Changeset
    alias QPBX.Core.Destination

    @primary_key false
    embedded_schema do
      field :key, :string
      field :type, :string
      field :id, :binary_id
      field :number, :string
    end

    def changeset(option, attrs, tenant_id) do
      option
      |> cast(attrs, [:key, :type, :id, :number], empty_values: [""])
      |> validate_required([:key, :type])
      |> validate_inclusion(:key, ~w(1 2 3 4 5 6 7 8 9 0 * #))
      |> Destination.validate(tenant_id, type: :type, id: :id, number: :number)
    end
  end

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "ivrs" do
    field :tenant_id, :binary_id
    field :name, :string
    field :prompt_id, :binary_id
    field :system_prompt, :string
    field :timeout_seconds, :integer, default: 5
    field :attempts, :integer, default: 3
    field :direct_dial, :boolean, default: false
    field :invalid_prompt_id, :binary_id
    field :invalid_system_prompt, :string
    field :connect_with, :string, default: "ring"
    embeds_many :options, Option, on_replace: :delete
    field :timeout_type, :string
    field :timeout_id, :binary_id
    field :timeout_number, :string
    field :invalid_type, :string
    field :invalid_id, :binary_id
    field :invalid_number, :string
    timestamps(type: :utc_datetime)
  end

  def keys, do: @keys

  def changeset(ivr, attrs) do
    # Options given are the whole list (not merged with the saved ones). An empty list is
    # cast against the saved options, so that removing the last key is a change.
    given =
      Enum.find_value([:options | ~w(options options_sort options_drop)], &Map.get(attrs, &1))

    ivr = if given in [nil, []], do: ivr, else: %{ivr | options: []}

    ivr
    |> cast(
      attrs,
      ~w(name prompt_id system_prompt timeout_seconds attempts direct_dial timeout_type
         timeout_id timeout_number invalid_type invalid_id invalid_number invalid_prompt_id
         invalid_system_prompt connect_with)a,
      empty_values: [""]
    )
    |> cast_embed(:options,
      with: &Option.changeset(&1, &2, ivr.tenant_id),
      sort_param: :options_sort,
      drop_param: :options_drop
    )
    |> validate_required([:name, :timeout_seconds, :attempts])
    |> validate_length(:name, max: 80)
    |> validate_number(:timeout_seconds, greater_than_or_equal_to: 1, less_than_or_equal_to: 30)
    |> validate_number(:attempts, greater_than_or_equal_to: 1, less_than_or_equal_to: 5)
    |> validate_inclusion(:connect_with, ~w(ring music))
    |> one_greeting(:prompt_id, :system_prompt)
    |> one_greeting(:invalid_prompt_id, :invalid_system_prompt)
    |> unique_keys()
    |> Destination.validate(ivr.tenant_id,
      type: :timeout_type,
      id: :timeout_id,
      number: :timeout_number
    )
    |> Destination.validate(ivr.tenant_id,
      type: :invalid_type,
      id: :invalid_id,
      number: :invalid_number
    )
    |> unique_constraint(:name, name: :ivrs_tenant_id_name_index)
  end

  # A prompt of the tenant's or a system one, not both.
  defp one_greeting(cs, prompt, system) do
    if get_field(cs, prompt) && get_field(cs, system),
      do: add_error(cs, prompt, "choose one recording"),
      else: cs
  end

  defp unique_keys(cs) do
    keys = for o <- get_field(cs, :options) || [], do: o.key

    if length(keys) == length(Enum.uniq(keys)),
      do: cs,
      else: add_error(cs, :options, "each key can be used once")
  end
end
