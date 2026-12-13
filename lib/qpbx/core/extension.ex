defmodule QPBX.Core.Extension do
  @moduledoc "An internal number of a tenant, with its call features. Its devices ring together."
  use Ecto.Schema
  import Ecto.Changeset
  alias QPBX.Core.E164

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "extensions" do
    field :tenant_id, :binary_id
    field :number, :string
    field :name, :string
    field :external_caller_id, :string
    field :dnd, :boolean, default: false
    field :call_waiting, :boolean, default: true
    field :forward_always, :string
    field :forward_busy, :string
    field :forward_no_answer, :string
    field :no_answer_seconds, :integer, default: 20
    field :follow_me_enabled, :boolean, default: false
    field :follow_me_numbers, {:array, :string}, default: []
    # audio: its phones ring; fax: every call is received as a fax into fax_box_id, no phone
    # rings; mixed: answered, a fax tone heard in the first seconds makes it a fax, else its
    # phones ring.
    field :call_type, :string, default: "audio"
    field :fax_box_id, :binary_id
    # Wake a mobile app (Meow) with a push before ringing (QPBX.Core.PushSettings has the token).
    field :push_wake, :boolean, default: false
    # One of the tenant's prompts, played to whoever answers the extension's outside calls
    # before they are connected (Telephony plays it only if it is the tenant's).
    field :announce_prompt_id, :binary_id
    # May listen to, whisper on or join any call of the tenant's extensions (#51).
    field :may_listen, :boolean, default: false
    # Where its devices are unless they have their own (QPBX.Core.Locations, #58).
    field :location_id, :binary_id
    has_many :devices, QPBX.Core.Device
    timestamps(type: :utc_datetime)
  end

  @fields ~w(number name external_caller_id dnd call_waiting forward_always forward_busy
             forward_no_answer no_answer_seconds follow_me_enabled follow_me_numbers call_type
             fax_box_id push_wake announce_prompt_id may_listen location_id)a
  @call_types ~w(audio fax mixed)

  def call_types, do: @call_types

  def changeset(ext, attrs) do
    ext
    |> cast(attrs, @fields)
    |> validate_required([:number, :name])
    |> QPBX.Core.Formats.validate_short_number(:number)
    |> validate_length(:name, max: 100)
    |> E164.validate(:external_caller_id)
    |> E164.validate_target(:forward_always)
    |> E164.validate_target(:forward_busy)
    |> E164.validate_target(:forward_no_answer)
    |> not_itself(~w(forward_always forward_busy forward_no_answer)a)
    |> E164.validate_targets(:follow_me_numbers)
    |> validate_number(:no_answer_seconds,
      greater_than_or_equal_to: 5,
      less_than_or_equal_to: 120
    )
    |> validate_length(:follow_me_numbers, max: 5)
    |> validate_inclusion(:call_type, @call_types)
    |> fax_box_needed()
    |> unique_constraint([:tenant_id, :number], error_key: :number)
  end

  defp fax_box_needed(cs) do
    if get_field(cs, :call_type) in ~w(fax mixed) and is_nil(get_field(cs, :fax_box_id)),
      do: add_error(cs, :fax_box_id, "choose the fax box its faxes go to"),
      else: cs
  end

  # Forwarding an extension to itself would loop until the call is dropped.
  defp not_itself(cs, fields) do
    number = get_field(cs, :number)

    Enum.reduce(fields, cs, fn f, acc ->
      if number && get_field(acc, f) == number,
        do: add_error(acc, f, "cannot be the extension itself"),
        else: acc
    end)
  end
end
