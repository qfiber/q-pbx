defmodule QPBX.Core.CallSettings do
  @moduledoc """
  How a company's calls behave where no object of its own says it (#71): one row per tenant,
  these defaults until it saves its own. Call control reads it from the tenant's snapshot
  (`QPBX.Telephony.Cache.settings/1`), so a change applies to the next call.

  - Voicemail: the longest message, the silence that ends one, wrong PINs before goodbye.
  - Wake-up calls: tries, minutes between them, how long the phones ring, how long a snooze lasts.
  - `click_ring_seconds`: how long the own phone rings for a call started in the portal or the API.
  - `outside_ring_seconds`: how long an outside number rings before the call gives up (no answer).
  - `paging_ring_seconds`, `intercom_ring_seconds`: a phone that does not answer by itself.
  - `announce_max_seconds`: the most of a recording played to a called party before connecting.
  - `ivr_digit_seconds`: the wait for another digit in a menu.
  - `conference_pin_tries`.
  - `queue_retry_seconds`: before a caller no agent answered is offered again;
    `queue_away_seconds`: before an agent whose phone could not be reached is.
  - `emergency_callback_minutes`: how long calls back after an emergency call ring who made it.
  - `pause_reasons`: what a queue agent's pause can be for, in the order phones pick them (the
    digit after the pause code). The first five are keys the portal translates.
  - `fax_mail_sender_per_hour`, `fax_mail_box_per_hour`: faxes taken by email in an hour.
  - `outside_prefix` (#87): the digits a phone may dial before an outside number (one or two,
    often 9; none by default), taken off before anything else sees the number; with
    `outside_prefix_only` an outside number needs it. No number of the company may start with it.
  """
  use Ecto.Schema
  import Ecto.Changeset
  alias QPBX.Core.{Changes, Dialable, Formats, Scope}
  alias QPBX.Repo

  @ranges [
    voicemail_max_seconds: {10, 600},
    voicemail_silence_seconds: {2, 30},
    voicemail_pin_tries: {1, 5},
    wakeup_tries: {1, 10},
    wakeup_retry_minutes: {1, 60},
    wakeup_ring_seconds: {10, 60},
    wakeup_snooze_minutes: {1, 60},
    click_ring_seconds: {10, 120},
    outside_ring_seconds: {10, 300},
    # FreeSWITCH's conference takes 10 or more.
    paging_ring_seconds: {10, 60},
    intercom_ring_seconds: {5, 60},
    announce_max_seconds: {5, 60},
    ivr_digit_seconds: {1, 10},
    conference_pin_tries: {1, 5},
    queue_retry_seconds: {1, 60},
    queue_away_seconds: {5, 600},
    emergency_callback_minutes: {10, 1440},
    fax_mail_sender_per_hour: {1, 300},
    fax_mail_box_per_hour: {1, 1000}
  ]

  # One digit on a phone.
  @most_reasons 9

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "call_settings" do
    field :tenant_id, :binary_id
    field :voicemail_max_seconds, :integer, default: 180
    field :voicemail_silence_seconds, :integer, default: 5
    field :voicemail_pin_tries, :integer, default: 3
    field :wakeup_tries, :integer, default: 4
    field :wakeup_retry_minutes, :integer, default: 5
    field :wakeup_ring_seconds, :integer, default: 45
    field :wakeup_snooze_minutes, :integer, default: 10
    field :click_ring_seconds, :integer, default: 30
    field :outside_ring_seconds, :integer, default: 60
    field :paging_ring_seconds, :integer, default: 10
    field :intercom_ring_seconds, :integer, default: 20
    field :announce_max_seconds, :integer, default: 30
    field :ivr_digit_seconds, :integer, default: 2
    field :conference_pin_tries, :integer, default: 3
    field :queue_retry_seconds, :integer, default: 3
    field :queue_away_seconds, :integer, default: 30
    field :emergency_callback_minutes, :integer, default: 60
    field :fax_mail_sender_per_hour, :integer, default: 30
    field :fax_mail_box_per_hour, :integer, default: 100
    field :pause_reasons, {:array, :string}, default: ~w(break lunch meeting training other)
    field :outside_prefix, :string
    field :outside_prefix_only, :boolean, default: false
    timestamps(type: :utc_datetime)
  end

  @type t :: %__MODULE__{}

  @doc "The least and most a setting may be."
  @spec range(atom()) :: {integer(), integer()}
  def range(field), do: Keyword.fetch!(@ranges, field)

  @doc "The company's settings: its own, else the defaults."
  @spec get(Scope.t()) :: t()
  def get(%Scope{kind: :tenant, tenant_id: tid} = scope), do: Scope.run(scope, fn -> of(tid) end)

  @doc false
  # For call control's snapshot, inside the tenant's scope.
  def of(tid), do: Repo.get_by(__MODULE__, tenant_id: tid) || %__MODULE__{tenant_id: tid}

  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(settings, attrs \\ %{}) do
    fields = Keyword.keys(@ranges)

    settings
    |> cast(attrs, [:pause_reasons, :outside_prefix, :outside_prefix_only | fields])
    |> validate_required(fields)
    |> validate_format(:outside_prefix, ~r/\A[1-9]\d?\z/,
      message: "one or two digits, not starting with 0"
    )
    |> validate_change(:outside_prefix, &prefix_free(settings.tenant_id, &1, &2))
    |> Formats.validate_ranges(@ranges)
    |> update_change(:pause_reasons, &tidy/1)
    |> validate_length(:pause_reasons, max: @most_reasons)
    |> validate_change(:pause_reasons, &pause_reasons/2)
    |> unique_constraint(:tenant_id)
  end

  # The company's numbers (and parking's) must not start with it: a phone dialling them would go out.
  defp prefix_free(tid, field, prefix) do
    case tid && Dialable.starting_with(tid, prefix) do
      [_ | _] = numbers ->
        [
          {field,
           {"the company's numbers start with it: %{numbers}", numbers: Enum.join(numbers, ", ")}}
        ]

      _ ->
        []
    end
  end

  # Null is none, as an empty list.
  defp tidy(reasons) do
    for r <- reasons || [],
        r = r |> to_string() |> String.split() |> Enum.join(" "),
        r != "",
        do: r
  end

  defp pause_reasons(field, reasons) do
    cond do
      Enum.any?(reasons, &(String.length(&1) > 40 or not String.printable?(&1))) ->
        [{field, {"at most %{max} characters each", max: 40}}]

      Enum.uniq_by(reasons, &String.downcase/1) != reasons ->
        [{field, "the same one twice"}]

      true ->
        []
    end
  end

  @doc "Changes the given ones, audited; announces `ConfigChanged` (kind `call_settings`)."
  @spec save(Scope.t(), map(), term()) :: {:ok, t()} | {:error, Ecto.Changeset.t()}
  def save(%Scope{kind: :tenant, tenant_id: tid} = scope, attrs, actor) do
    Scope.run(scope, fn ->
      tid |> of() |> changeset(attrs) |> Changes.save(actor, "call_settings.update")
    end)
    |> Changes.announce(tid, "call_settings")
  end
end
