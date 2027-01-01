defmodule QPBX.Reach.Queue do
  @moduledoc """
  The calls waiting to be placed and the company's rules on them (`QPBX.Reach.Settings`).

  Looked at when asked for (`first_look/1`) and each time one is due (`take/4`, by the cell's
  leader only), in this order: a number that opted out, Reach no longer in the plan, waited too
  long, outside the calling hours (waits for them, or refused), the plan's calls this month, the
  calls to that number. A refusal is the call's result (`refused` and a reason below, or
  `opted_out`); for a call already tried, its last try's outcome stays the result.
  """
  import Ecto.Query
  alias QPBX.{Core, Reach, Repo}
  alias QPBX.Core.{LocalDay, Scope}
  alias QPBX.Reach.{Call, OptOut, Rules}

  @doc "When a call asked for now may be placed, and until when."
  def due(settings, at) do
    at = DateTime.truncate(at, :second)
    %{due_at: at, expires_at: DateTime.add(at, settings.max_wait_hours, :hour)}
  end

  @doc """
  What becomes of a call asked for now, before it is stored: refused, or due (when the calling
  hours open).
  """
  def first_look(call) do
    tenant = Core.get_tenant(call.tenant_id)
    now = DateTime.utc_now()

    case check(call, rules(tenant, Core.effective_limits(tenant), now)) do
      :ok -> %{}
      {:wait, at} -> %{due_at: at}
      {:refuse, reason} -> Reach.ended(call, outcome(call, reason), reason)
    end
  end

  @doc "The companies with a call due."
  def due_tenants(now),
    do:
      Repo.all(
        from c in Call,
          where: not is_nil(c.due_at) and c.due_at <= ^now,
          where: c.tenant_id not in ^QPBX.Core.moving_tenants(),
          distinct: true,
          select: c.tenant_id
      )

  @doc "How many calls of the cell are handed to be dialled or ring."
  def dialling,
    do:
      Repo.aggregate(
        from(c in Call, where: is_nil(c.due_at) and c.status in ["waiting", "ringing"]),
        :count
      )

  @doc "The same of one company, those in progress too."
  def dialling(tid) do
    Repo.aggregate(
      from(c in Call, where: c.tenant_id == ^tid and is_nil(c.due_at) and c.status != "done"),
      :count
    )
  end

  @doc """
  Up to `room` calls of a company to dial now, marked as handed over: within its pacing, each one
  allowed by its rules. `limits`: the plan's.
  """
  def take(tenant, limits, room, now) do
    rules = rules(tenant, limits, now)
    %{at_once: at_once, per_minute: per_minute} = rules.settings

    free =
      Enum.min([
        room,
        at_once - in_progress(tenant.id),
        per_minute - tries(tenant.id, DateTime.add(now, -60))
      ])

    for call <- waiting(tenant.id, now, free),
        look(call, rules) == :ok,
        claim(call, now),
        do: call
  end

  defp waiting(_tid, _now, free) when free <= 0, do: []

  defp waiting(tid, now, free),
    do:
      Repo.all(
        from c in Call,
          where: c.tenant_id == ^tid and c.due_at <= ^now,
          order_by: [c.due_at, c.inserted_at],
          limit: ^free
      )

  # Once, whoever else looks at it.
  defp claim(call, now) do
    at = DateTime.truncate(now, :second)

    {n, _} =
      Repo.update_all(from(c in Call, where: c.id == ^call.id and not is_nil(c.due_at)),
        set: [due_at: nil, tried_at: call.tried_at ++ [at], updated_at: DateTime.utc_now()]
      )

    n == 1
  end

  @doc "Handed over but not dialled, the plan's lines all in use: due again in a moment."
  def put_back(id) do
    case Repo.get(Call, id) do
      %Call{status: "waiting", due_at: nil} = call ->
        due = DateTime.utc_now() |> DateTime.add(10) |> DateTime.truncate(:second)
        Repo.update!(Ecto.Changeset.change(call, due_at: due, tried_at: untried(call)))

      _ ->
        :ok
    end

    :ok
  end

  @doc """
  What to change on a call whose try just ended, when the company wants it tried again; nil
  otherwise. Only one that was never answered.
  """
  # Given up by a rule, or the company only trying its menu.
  def retry(_call, :ended, %{final: true}), do: nil
  def retry(%{test: true}, _type, _data), do: nil

  def retry(
        %{answered_at: nil, tried_at: [_ | _] = tried} = call,
        :ended,
        %{outcome: outcome} = data
      ) do
    settings = Reach.settings(scope(call.tenant_id))
    outcome = to_string(outcome)

    if outcome in settings.retry_outcomes and length(tried) <= settings.retries do
      settings
      |> due(DateTime.add(DateTime.utc_now(), settings.retry_minutes, :minute))
      |> Map.merge(%{
        status: "waiting",
        outcome: outcome,
        reason: data.reason,
        tried_outcomes: tried_outcomes(call, tried, outcome)
      })
    end
  end

  def retry(_call, _type, _data), do: nil

  # What every check of one company needs, read once for all its calls.
  defp rules(tenant, limits, now) do
    scope = scope(tenant.id)

    %{
      tenant: tenant,
      settings: Reach.settings(scope),
      holidays: Core.list_holidays(scope),
      plan?: Core.plan_feature?(tenant, "reach"),
      per_month: limits[:reach_calls_per_month],
      now: now
    }
  end

  defp scope(tid), do: %Scope{kind: :tenant, tenant_id: tid}

  # `:ok` to dial it, or nil: refused, or waiting for later.
  defp look(call, rules) do
    case check(call, rules) do
      :ok ->
        :ok

      {:wait, at} ->
        call |> Ecto.Changeset.change(due_at: at) |> Repo.update!() |> Reach.changed()
        nil

      {:refuse, reason} ->
        Reach.step(call.id, :ended, %{outcome: outcome(call, reason), reason: reason, final: true})

        nil
    end
  end

  defp outcome(_call, "opted_out"), do: "opted_out"
  defp outcome(%{tried_at: [_ | _], outcome: last}, _reason) when is_binary(last), do: last
  defp outcome(_call, _reason), do: "refused"

  defp check(call, rules) do
    cond do
      opted_out?(call) -> {:refuse, "opted_out"}
      not rules.plan? -> {:refuse, "not_in_plan"}
      DateTime.after?(rules.now, call.expires_at) -> {:refuse, "waited_too_long"}
      # The rules below spare the people called; a test is the company's own.
      call.test -> month_left(call, rules)
      true -> hours(call, rules)
    end
  end

  defp opted_out?(call),
    do:
      Repo.exists?(
        from o in OptOut, where: o.tenant_id == ^call.tenant_id and o.number == ^call.number
      )

  defp hours(call, %{settings: s} = rules) do
    case Rules.hours(s, rules.holidays, Rules.zone(call, s, rules.tenant), rules.now) do
      :open ->
        counts(call, rules)

      {:closed, opens} ->
        if waits?(call, s, opens), do: {:wait, opens}, else: {:refuse, "outside_hours"}
    end
  end

  defp waits?(call, settings, opens),
    do:
      settings.outside_hours == "wait" and opens != nil and
        not DateTime.after?(opens, call.expires_at)

  defp counts(call, %{settings: s} = rules) do
    with :ok <- month_left(call, rules) do
      if is_integer(s.calls_per_number) and to_number(call, s, rules.now) >= s.calls_per_number,
        do: {:refuse, "number_limit"},
        else: :ok
    end
  end

  # A retry is the same call.
  defp month_left(call, rules) do
    if call.tried_at == [] and is_integer(rules.per_month) and
         month(rules.tenant, rules.now) >= rules.per_month,
       do: {:refuse, "monthly_limit"},
       else: :ok
  end

  @doc "The company's calls tried for the first time since its month began."
  def month(tenant, now) do
    start =
      now
      |> DateTime.shift_zone!(tenant.timezone)
      |> DateTime.to_date()
      |> Date.beginning_of_month()
      |> LocalDay.start(tenant.timezone)

    Repo.aggregate(
      from(c in Call,
        where:
          c.tenant_id == ^tenant.id and c.updated_at >= ^start and
            fragment("?[1]", c.tried_at) >= ^start
      ),
      :count
    )
  end

  defp in_progress(tid),
    do:
      Repo.aggregate(
        from(c in Call, where: c.tenant_id == ^tid and is_nil(c.due_at) and c.status != "done"),
        :count
      )

  defp to_number(call, settings, now) do
    since = DateTime.add(now, -settings.per_number_hours, :hour)
    count_tries(from(c in Call, where: c.number == ^call.number), call.tenant_id, since)
  end

  defp tries(tid, since), do: count_tries(Call, tid, since)

  # updated_at is never before a call's last try.
  defp count_tries(query, tid, since),
    do:
      Repo.one(
        from c in query,
          inner_lateral_join: t in fragment("SELECT unnest(?) AS at", c.tried_at),
          on: true,
          where: c.tenant_id == ^tid and c.updated_at >= ^since and t.at > ^since,
          select: count()
      )

  @doc "How each of the tries `tried` ended, the last one (when it is new) with `outcome`."
  def tried_outcomes(call, tried, outcome) do
    if length(tried) > length(call.tried_outcomes),
      do: call.tried_outcomes ++ [outcome],
      else: call.tried_outcomes
  end

  @doc "The tries of a call without the last, which never rang."
  def untried(call), do: Enum.drop(call.tried_at, -1)
end
