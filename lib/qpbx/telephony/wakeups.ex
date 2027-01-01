defmodule QPBX.Telephony.Wakeups do
  @moduledoc """
  Wake-up calls (#52): one per extension, at a local time of day in the company's time zone,
  once or every day. Set from the phone (`*68`, `QPBX.Telephony.WakeupFlow`), the portal or the
  API; placed by `Wakeups.Scheduler` (once per cell).

  A wake-up is tried up to 4 times, 5 minutes apart (the company's call settings): not answered, or answered without 1 or
  5, is a try missed (`missed`); the last one missed tells the front desk (`failed`, an alert).
  1 confirms, 5 snoozes (`wakeup_snooze_minutes`, 10 by default) (the tries start again). A daily one then moves to the
  next day; a once one stays listed with its result and nothing more to place. Each change
  publishes `QPBX.Events.WakeupEvent`.
  """
  import Ecto.Query
  alias QPBX.Core
  alias QPBX.Core.{LocalDay, Scope}
  alias QPBX.Events
  alias QPBX.Events.WakeupEvent
  alias QPBX.Repo
  alias QPBX.Telephony.{Cache, Wakeup}

  @doc "The company's wake-ups, earliest time first."
  def list(%Scope{kind: :tenant, tenant_id: tid} = scope),
    do:
      Scope.run(scope, fn ->
        Repo.all(from w in Wakeup, where: w.tenant_id == ^tid, order_by: [w.at, w.inserted_at])
      end)

  @doc """
  Sets (or changes) the wake-up of extension `ext_id`: `%{"at" => "07:30", "daily" => bool}`.
  `{:ok, wakeup}`, `{:error, :not_found}` or `{:error, changeset}`. Audited.
  """
  def set(%Scope{kind: :tenant, tenant_id: tid} = scope, ext_id, attrs, actor) do
    with %{} <- Cache.extension(Cache.tenant(tid), :id, ext_id) || {:error, :not_found} do
      Scope.run(scope, fn -> save(tid, ext_id, attrs, actor) end)
    end
  end

  defp save(tid, ext_id, attrs, actor) do
    old = Repo.get_by(Wakeup, extension_id: ext_id, tenant_id: tid)
    cs = Wakeup.changeset(old || %Wakeup{tenant_id: tid, extension_id: ext_id}, attrs)

    with {:ok, w} <- cs |> scheduled(tid, DateTime.utc_now()) |> Repo.insert_or_update() do
      Core.audit(actor, "wakeup.set", nil, %{
        tenant_id: tid,
        extension_id: ext_id,
        at: Time.to_string(w.at),
        daily: w.daily
      })

      publish("set", w)
      {:ok, w}
    end
  end

  defp scheduled(%{valid?: false} = cs, _tid, _now), do: cs

  defp scheduled(cs, tid, now) do
    at = Ecto.Changeset.get_field(cs, :at)
    Ecto.Changeset.change(cs, next_at: next(at, zone(tid), now), tries: 0, calling_at: nil)
  end

  @doc "Cancels a wake-up of the company (its id): `:ok` or `{:error, :not_found}`. Audited."
  def cancel(%Scope{kind: :tenant, tenant_id: tid} = scope, id, actor) do
    Scope.run(scope, fn ->
      with {:ok, _} <- Ecto.UUID.cast(id),
           %Wakeup{} = w <- Repo.get_by(Wakeup, id: id, tenant_id: tid),
           {:ok, _} <- Repo.delete(w) do
        Core.audit(actor, "wakeup.cancel", nil, %{tenant_id: tid, extension_id: w.extension_id})
        publish("cancelled", w)
        :ok
      else
        _ -> {:error, :not_found}
      end
    end)
  end

  @doc "The extension's own wake-up (`*68`), or nil."
  def of_extension(tid, ext_id),
    do: Repo.get_by(Wakeup, tenant_id: tid, extension_id: ext_id)

  @doc """
  The next time `at` (a local time of day in `zone`) comes after `now`, in UTC: today's, or
  tomorrow's once it has passed. A time skipped by a clock change is the first moment after it.
  """
  def next(%Time{} = at, zone, %DateTime{} = now) do
    today = now |> DateTime.shift_zone!(zone) |> DateTime.to_date()
    t = LocalDay.at(today, at, zone)
    t = if DateTime.compare(t, now) == :gt, do: t, else: LocalDay.at(Date.add(today, 1), at, zone)
    DateTime.truncate(t, :second)
  end

  defp zone(tid), do: (Core.get_tenant(tid) || %{timezone: "Etc/UTC"}).timezone || "Etc/UTC"

  ## For the scheduler (every company's rows, outside a tenant scope)

  @doc false
  # Wake-ups due now, not ringing.
  def due(now),
    do:
      Repo.all(
        from w in Wakeup,
          where: w.next_at <= ^now and is_nil(w.calling_at),
          where: w.tenant_id not in ^QPBX.Core.moving_tenants(),
          order_by: w.next_at
      )

  @doc false
  def ringing(tid),
    do:
      Repo.aggregate(
        from(w in Wakeup, where: w.tenant_id == ^tid and not is_nil(w.calling_at)),
        :count
      )

  @doc false
  # Attempts with no result: not answered, or answered and left. 75 seconds leave time for the
  # message three times; longer where the phones ring longer.
  def stale(now) do
    from(w in Wakeup, where: w.calling_at < ^DateTime.add(now, -75))
    |> Repo.all()
    |> Enum.filter(fn w ->
      wait = Cache.settings(w.tenant_id).wakeup_ring_seconds + 30
      DateTime.compare(w.calling_at, DateTime.add(now, -wait)) == :lt
    end)
  end

  @doc false
  # An attempt rings now.
  def calling(%Wakeup{} = w, now) do
    w = w |> Ecto.Changeset.change(calling_at: now, tries: w.tries + 1) |> Repo.update!()
    publish("calling", w)
    w
  end

  @doc false
  # The attempt was answered: its wait for a result starts again, for the message and the key.
  def answered(id, now \\ DateTime.utc_now()) do
    from(w in Wakeup, where: w.id == ^id and not is_nil(w.calling_at))
    |> Repo.update_all(set: [calling_at: DateTime.truncate(now, :second)])

    :ok
  end

  @doc """
  How an attempt of wake-up `id` ended: `:confirmed`, `:snoozed` or `:missed`. Its next call
  follows from it; a wake-up cancelled meanwhile is left alone.
  """
  def result(id, outcome, now \\ DateTime.utc_now()) do
    with %Wakeup{calling_at: %DateTime{}} = w <- Repo.get(Wakeup, id) do
      {changes, type} = after_attempt(w, outcome, DateTime.truncate(now, :second))
      new = w |> Ecto.Changeset.change(Map.put(changes, :calling_at, nil)) |> Repo.update!()
      # The event counts the try that ended, before a finished wake-up starts again at 0.
      publish(type, %{new | tries: w.tries})
      new
    end
  end

  defp after_attempt(w, :snoozed, now),
    do:
      {%{
         next_at: DateTime.add(now, Cache.settings(w.tenant_id).wakeup_snooze_minutes, :minute),
         tries: 0,
         last_result: "snoozed",
         last_at: now
       }, "snoozed"}

  defp after_attempt(w, :confirmed, now),
    do: {Map.merge(%{last_result: "confirmed", last_at: now}, done(w, now)), "confirmed"}

  defp after_attempt(w, :missed, now) do
    settings = Cache.settings(w.tenant_id)

    if w.tries >= settings.wakeup_tries,
      do: {Map.merge(%{last_result: "failed", last_at: now}, done(w, now)), "failed"},
      else: {%{next_at: DateTime.add(now, settings.wakeup_retry_minutes, :minute)}, "missed"}
  end

  # This wake-up is over: a daily one waits for tomorrow's time, a once one for nothing.
  defp done(%{daily: true} = w, now), do: %{tries: 0, next_at: next(w.at, zone(w.tenant_id), now)}
  defp done(_w, _now), do: %{tries: 0, next_at: nil}

  defp publish(type, w) do
    ext = Cache.extension(Cache.tenant(w.tenant_id), :id, w.extension_id)

    Events.publish(%WakeupEvent{
      type: type,
      tenant_id: w.tenant_id,
      wakeup_id: w.id,
      extension_id: w.extension_id,
      extension: ext && ext.number,
      wake_time: w.at |> Time.to_string() |> String.slice(0, 5),
      daily: w.daily,
      next_at: w.next_at,
      try: w.tries,
      at: DateTime.utc_now()
    })
  end
end
