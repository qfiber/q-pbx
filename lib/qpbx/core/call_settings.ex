defmodule QPBX.Core.CallSettings do
  @moduledoc """
  How a company's calls behave where no object of its own says it (#71): one row per tenant,
  these defaults until it saves its own. Call control reads it from the tenant's snapshot
  (`QPBX.Telephony.Cache.settings/1`), so a change applies to the next call.

  - Voicemail: the longest message, the silence that ends one, wrong PINs before goodbye.
  - Wake-up calls: tries, minutes between them, how long the phones ring.
  - `click_ring_seconds`: how long the own phone rings for a call started in the portal or the API.
  - `paging_ring_seconds`, `intercom_ring_seconds`: a phone that does not answer by itself.
  - `announce_max_seconds`: the most of a recording played to a called party before connecting.
  - `ivr_digit_seconds`: the wait for another digit in a menu.
  - `conference_pin_tries`.
  - `queue_retry_seconds`: before a caller no agent answered is offered again;
    `queue_away_seconds`: before an agent whose phone could not be reached is.
  - `emergency_callback_minutes`: how long calls back after an emergency call ring who made it.
  """
  use Ecto.Schema
  import Ecto.Changeset
  alias QPBX.Core.{Changes, Formats, Scope}
  alias QPBX.Repo

  @ranges [
    voicemail_max_seconds: {10, 600},
    voicemail_silence_seconds: {2, 30},
    voicemail_pin_tries: {1, 5},
    wakeup_tries: {1, 10},
    wakeup_retry_minutes: {1, 60},
    wakeup_ring_seconds: {10, 60},
    click_ring_seconds: {10, 120},
    # FreeSWITCH's conference takes 10 or more.
    paging_ring_seconds: {10, 60},
    intercom_ring_seconds: {5, 60},
    announce_max_seconds: {5, 60},
    ivr_digit_seconds: {1, 10},
    conference_pin_tries: {1, 5},
    queue_retry_seconds: {1, 60},
    queue_away_seconds: {5, 600},
    emergency_callback_minutes: {10, 1440}
  ]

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
    field :click_ring_seconds, :integer, default: 30
    field :paging_ring_seconds, :integer, default: 10
    field :intercom_ring_seconds, :integer, default: 20
    field :announce_max_seconds, :integer, default: 30
    field :ivr_digit_seconds, :integer, default: 2
    field :conference_pin_tries, :integer, default: 3
    field :queue_retry_seconds, :integer, default: 3
    field :queue_away_seconds, :integer, default: 30
    field :emergency_callback_minutes, :integer, default: 60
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
    |> cast(attrs, fields)
    |> validate_required(fields)
    |> Formats.validate_ranges(@ranges)
    |> unique_constraint(:tenant_id)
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
