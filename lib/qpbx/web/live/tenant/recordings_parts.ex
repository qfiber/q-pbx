defmodule QPBX.Web.Tenant.RecordingsParts do
  @moduledoc "The recordings page's section on how long recordings are kept and the storage they take."
  use QPBX.Web, :html
  import QPBX.Web.Dashboard, only: [meter: 1]

  attr :retention, :map, required: true
  attr :space, :map, required: true

  def retention(assigns) do
    ~H"""
    <section
      id="recording-retention"
      class="rounded-[12px] border border-hairline bg-base-100 shadow-card p-5 sm:p-6 mt-6"
    >
      <.section
        title={gettext("How long recordings are kept")}
        icon="hero-clock"
        hint={retention_hint(@retention)}
      >
        <form phx-submit="retention" id="retention-form" class="flex flex-wrap items-end gap-3">
          <label class="text-xs text-muted">
            {gettext("Remove after (days)")}
            <input
              type="number"
              name="days"
              min="1"
              max={@retention.max || 3650}
              value={@retention.days}
              placeholder={@retention.max && to_string(@retention.max)}
              class="input input-sm block w-40"
            />
          </label>
          <label class="text-xs text-muted">
            {gettext("Keep at least (days)")}
            <input
              type="number"
              name="min_days"
              min="1"
              max={@retention.max || 3650}
              value={@retention.min_days}
              class="input input-sm block w-40"
            />
          </label>
          <.button>{gettext("Save")}</.button>
        </form>
        <p class="mt-3 text-sm text-muted">
          {gettext(
            "Keep at least: no younger recording can be removed, by hand or for lack of space. Empty: no minimum."
          )}
        </p>

        <div id="recording-storage" class="mt-5 text-sm">
          <p>{used(@space)}</p>
          <.meter :if={@space.limit_bytes} used={@space.used_bytes} of={@space.limit_bytes} />
          <p :if={@space.over_bytes > 0} id="recording-storage-over" class="mt-2 text-error">
            {gettext("%{over} GB over your plan. Ask your provider for more storage.",
              over: Float.ceil(@space.over_bytes / 1_000_000_000, 1)
            )}
          </p>
          <p :if={@space.limit_bytes} class="mt-2 text-muted">{when_full(@retention.min_days)}</p>
        </div>
      </.section>
    </section>
    """
  end

  def retention_error(%{errors: errors}, retention) do
    case errors[:recording_min_days] do
      {_, [days: days]} ->
        gettext("Keep at least: no more than the %{days} days recordings are kept.", days: days)

      _ ->
        days_error(retention)
    end
  end

  defp days_error(%{max: nil}), do: gettext("Days: 1 to 3650.")
  defp days_error(%{max: max}), do: gettext("Days: 1 to %{max} (your plan's most).", max: max)

  def must_be_kept,
    do: gettext("This recording is younger than the days recordings are kept at least.")

  defp used(%{limit_bytes: nil} = s), do: gettext("%{used} GB used.", used: gb(s.used_bytes))

  defp used(s),
    do:
      gettext("%{used} of %{allowed} GB used; %{left} GB left.",
        used: gb(s.used_bytes),
        allowed: gb(s.limit_bytes),
        left: gb(s.left_bytes)
      )

  defp when_full(nil),
    do: gettext("When it is full, the oldest recordings are removed, whatever their age.")

  defp when_full(days),
    do:
      gettext(
        "When it is full, only recordings older than %{days} days are removed, oldest first. Younger ones are kept and calls are still recorded, over your plan; your administrators and your provider are told.",
        days: days
      )

  defp gb(bytes), do: :erlang.float_to_binary(bytes / 1_000_000_000, decimals: 1)

  defp retention_hint(%{in_force: nil}),
    do:
      gettext(
        "Kept with no time limit (only your plan's storage applies). Set days to remove older recordings every night."
      )

  defp retention_hint(%{max: max, days: nil, in_force: max}),
    do:
      gettext(
        "Kept %{days} days, your plan's most. You can choose fewer; older ones are removed every night.",
        days: max
      )

  defp retention_hint(%{in_force: days}),
    do:
      gettext("Kept %{days} days; older ones are removed every night. Empty: your plan's.",
        days: days
      )
end
