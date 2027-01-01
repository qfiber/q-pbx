defmodule QPBX.Core.PlatformLimits do
  @moduledoc """
  The platform's limits (one row, #71), each used from the next time it is asked for:

  - sign-in: `login_failures` from one address block it for `login_block_hours`, as many again for
    `login_next_block_hours`; a session ends `session_hours` after sign-in, or after
    `session_idle_minutes` without activity (12 hours and 15 minutes are the most: ASVS);
  - alerts: `poor_calls` within `poor_calls_minutes`, `crashes` of one kind of process within
    `crashes_minutes`, a phone away for `phone_offline_minutes`, a company's recordings filling
    `recording_storage_percent` of its storage; repeats are told once in
    `alert_repeat_minutes`, and one address gets `alert_emails_per_hour` at most;
  - `api_requests_per_minute`: a platform key's (a company's keys: its plan's);
    `webhook_retry_hours`: how long a delivery is tried;
  - `provisioning_requests_per_minute`: phone settings files one address may fetch (an office's
    phones share one; each phone may fetch 6);
  - `fax_upload_mb`, `audio_upload_mb`, `csv_upload_mb` (and `csv_rows`), `backup_upload_mb`: the
    largest fax document; recording or greeting; CSV file to import; FreePBX backup (megabytes of 1,000,000 bytes). nginx lets through a little over the most of each range;
  - `directory_names_per_cell`, `directory_taken_per_hour`: on the directory of several cells only
    (`QPBX.Directory`), the names a cell may hold and how often it is told that one is taken;
    `directory_silent_minutes`, also only there: a cell not heard of for so long is an alert;
    `directory_taken_per_organization`: in such a cell, how much of that one organization may use
    (the directory's, copied to its cells as all the others are: `QPBX.Core.SharedSettings`);
    `move_mbit_per_second`, copied too: how fast a cell sends a company that moves to another one, so that
    calls keep their part of the line;
    `move_keep_days`, on the directory only: how long the old cell keeps its copy afterwards.
  """
  use Ecto.Schema
  import Ecto.Changeset
  alias QPBX.Core.{Audit, Formats, SharedSettings}
  alias QPBX.Repo

  @ranges [
    login_failures: {3, 20},
    login_block_hours: {1, 24},
    login_next_block_hours: {1, 168},
    session_hours: {1, 12},
    session_idle_minutes: {1, 15},
    poor_calls: {1, 100},
    poor_calls_minutes: {5, 120},
    crashes: {2, 50},
    crashes_minutes: {1, 60},
    phone_offline_minutes: {1, 1440},
    recording_storage_percent: {50, 95},
    alert_repeat_minutes: {5, 1440},
    alert_emails_per_hour: {1, 500},
    api_requests_per_minute: {30, 10_000},
    # 20 tries, at most 6 hours apart, last longer than this.
    webhook_retry_hours: {1, 48},
    provisioning_requests_per_minute: {10, 10_000},
    fax_upload_mb: {1, 50},
    audio_upload_mb: {1, 20},
    csv_upload_mb: {1, 10},
    csv_rows: {1, 10_000},
    backup_upload_mb: {10, 1000},
    directory_names_per_cell: {1_000, 2_000_000},
    directory_taken_per_hour: {100, 100_000},
    # Heartbeats are a minute apart, and an upgrade or a restart takes a few.
    directory_silent_minutes: {3, 1440},
    directory_taken_per_organization: {10, 1_000},
    move_mbit_per_second: {5, 10_000},
    move_keep_days: {1, 90}
  ]

  @primary_key {:id, :boolean, autogenerate: false}
  schema "platform_limits" do
    for {field, _} <- @ranges, do: field(field, :integer)
    timestamps(type: :utc_datetime)
  end

  @type t :: %__MODULE__{}

  @doc "The least and most a limit may be."
  @spec range(atom()) :: {integer(), integer()}
  def range(field), do: Keyword.fetch!(@ranges, field)

  @spec get() :: t()
  def get, do: Repo.get!(__MODULE__, true)

  @doc "The largest upload of a kind, in bytes."
  @spec max_bytes(:fax | :audio | :csv | :backup) :: pos_integer()
  def max_bytes(:fax), do: get().fax_upload_mb * 1_000_000
  def max_bytes(:audio), do: get().audio_upload_mb * 1_000_000
  def max_bytes(:csv), do: get().csv_upload_mb * 1_000_000
  def max_bytes(:backup), do: get().backup_upload_mb * 1_000_000

  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(limits, attrs \\ %{}) do
    fields = Keyword.keys(@ranges)

    limits
    |> cast(attrs, fields)
    |> validate_required(fields)
    |> Formats.validate_ranges(@ranges)
  end

  @doc "Changes the given ones, audited."
  @spec update(map(), term()) :: {:ok, t()} | {:error, Ecto.Changeset.t() | :directory}
  def update(attrs, actor) do
    with :ok <- SharedSettings.changeable(), do: get() |> changeset(attrs) |> save(actor)
  end

  defp save(cs, actor) do
    Repo.transaction(fn ->
      with {:ok, limits} <- Repo.update(cs),
           {:ok, _} <- Repo.insert(Audit.entry(actor, "platform_limits.update", nil, cs.changes)) do
        limits
      else
        {:error, e} -> Repo.rollback(e)
      end
    end)
  end
end
