defmodule QPBX.Reach do
  @moduledoc """
  Public API of Reach (#40): calls the system places for a company, whose own software asks for
  them; whoever answers gets one of the company's menus. This area keeps the calls, checks what
  is asked and records what came of it; call control places them (`QPBX.Telephony.reach_call/3`).
  See `lib/qpbx/reach/README.md`.
  """
  use Boundary,
    deps: [QPBX.Core, QPBX.Events, QPBX.Repo],
    exports: [Call, Settings, OptOut]

  import Ecto.Query, only: [from: 2, select: 3]
  import Ecto.Changeset, only: [add_error: 3, get_change: 2, get_field: 2, put_change: 3]
  alias QPBX.Core
  alias QPBX.Core.Scope
  alias QPBX.Events.{ReachCallChanged, ReachEvent}
  alias QPBX.Reach.{Call, OptOut, Queue, Search, Settings}
  alias QPBX.Repo

  @doc """
  Takes a company's call (`Call`'s fields: `number` as dialled or E.164, `ivr_id`, and
  optionally `from_number`, `prompt_id`, `ring_seconds`, `time_zone`, `external_id`, `test`), to be placed
  when the company's rules let it (`take/3`). One they refuse now is returned done, with its
  outcome. `{:ok, call}`, `{:error, :no_reach}` (not in the plan) or a changeset.
  """
  def submit(%Scope{kind: :tenant, tenant_id: tid} = scope, attrs, actor) do
    if plan?(tid) do
      settings = settings(scope)

      cs =
        %Call{tenant_id: tid}
        |> Call.changeset(attrs)
        |> callee(scope, settings)
        |> menu(scope)
        |> from_number(scope, settings)
        |> then(
          &if(get_field(&1, :ring_seconds),
            do: &1,
            else: put_change(&1, :ring_seconds, settings.ring_seconds)
          )
        )
        |> Ecto.Changeset.change(Queue.due(settings, DateTime.utc_now()))

      first = if cs.valid?, do: Queue.first_look(Ecto.Changeset.apply_changes(cs)), else: %{}
      cs = Ecto.Changeset.change(cs, first)

      scope |> Scope.run(fn -> insert(cs, actor) end) |> refused()
    else
      {:error, :no_reach}
    end
  end

  # One the rules refused at once has its result already.
  defp refused({:ok, %{status: "done"} = call} = ok) do
    announce(call, :ended, %{})
    ok
  end

  defp refused({:ok, call} = ok) do
    changed(call)
    ok
  end

  defp refused(error), do: error

  defp insert(cs, actor) do
    with {:ok, call} <- Repo.insert(cs) do
      Core.audit(actor, "reach.call", call, %{
        to: call.number,
        ivr_id: call.ivr_id,
        test: call.test
      })

      {:ok, call}
    end
  end

  @doc "Whether the company's plan has Reach."
  def plan?(tid), do: Core.plan_feature?(Core.get_tenant(tid), "reach")

  # A test call skips the rules that spare the people called, so it rings the company itself: an
  # extension, or the one test number of its settings.
  defp callee(cs, scope, settings) do
    typed = get_change(cs, :number)

    cond do
      not get_field(cs, :test) -> number(cs, scope)
      is_binary(typed) and extension?(scope, typed) -> cs
      true -> cs |> number(scope) |> test_number(settings)
    end
  end

  defp extension?(scope, number),
    do: Enum.any?(Core.list_extensions(scope), &(&1.number == number))

  defp test_number(cs, settings) do
    if not cs.valid? or get_change(cs, :number) == settings.test_number,
      do: cs,
      else: add_error(cs, :number, "is not an extension or the test number of the calling rules")
  end

  defp number(cs, scope, field \\ :number) do
    with to when is_binary(to) <- get_change(cs, field),
         {:ok, e164} <- Core.to_e164(scope, to) do
      put_change(cs, field, e164)
    else
      nil -> cs
      :error -> add_error(cs, field, "is not a number that can be called")
    end
  end

  defp menu(cs, scope) do
    id = get_change(cs, :ivr_id)

    if is_nil(id) or Enum.any?(Core.list_ivrs(scope), &(&1.id == id)),
      do: cs,
      else: add_error(cs, :ivr_id, "is not this organization's")
  end

  # One of the company's own numbers, else the settings', else its first.
  defp from_number(cs, scope, settings) do
    if get_change(cs, :from_number) do
      own_number(cs, scope)
    else
      own = own_numbers(scope)
      default = if settings.from_number in own, do: settings.from_number, else: List.first(own)
      put_change(cs, :from_number, default)
    end
  end

  defp own_number(cs, scope) do
    with typed when is_binary(typed) <- get_change(cs, :from_number),
         {:ok, e164} <- Core.to_e164(scope, typed),
         true <- e164 in own_numbers(scope) do
      put_change(cs, :from_number, e164)
    else
      nil -> cs
      _ -> add_error(cs, :from_number, "is not this organization's")
    end
  end

  defp own_numbers(scope), do: scope |> Core.list_dids() |> Enum.map(& &1.number) |> Enum.sort()

  ## The calls (QPBX.Reach.Search)

  defdelegate list(scope, filters, timezone, opts \\ []), to: Search
  defdelegate summary(scope, timezone), to: Search

  @doc "One of the company's calls, or nil."
  def get(%Scope{kind: :tenant, tenant_id: tid} = scope, id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> Scope.run(scope, fn -> Repo.get_by(Call, id: id, tenant_id: tid) end)
      :error -> nil
    end
  end

  @doc """
  Gives up a call still waiting to be placed (also one waiting for another try), audited.
  `{:ok, call}`, `{:error, :not_found}` or `{:error, :not_waiting}` (being dialled, or done).
  """
  def cancel(%Scope{kind: :tenant, tenant_id: tid} = scope, id, actor) do
    with %Call{} = call <- get(scope, id) || {:error, :not_found},
         {:ok, call} <- Scope.run(scope, fn -> cancel_waiting(call, tid, actor) end) do
      announce(call, :ended, %{})
      {:ok, call}
    end
  end

  # Only while it waits, whoever takes it meanwhile.
  defp cancel_waiting(call, tid, actor) do
    set = [status: "done", outcome: "cancelled", reason: nil, due_at: nil, ended_at: now()]

    waiting =
      from c in Call, where: c.id == ^call.id and c.tenant_id == ^tid, where: not is_nil(c.due_at)

    case Repo.update_all(select(waiting, [c], c), set: [updated_at: DateTime.utc_now()] ++ set) do
      {1, [cancelled]} ->
        Core.audit(actor, "reach.cancel", cancelled, %{to: cancelled.number})
        {:ok, cancelled}

      _ ->
        {:error, :not_waiting}
    end
  end

  ## The company's rules (QPBX.Reach.Settings)

  @doc "The rules in force: the company's, else the defaults."
  def settings(%Scope{kind: :tenant, tenant_id: tid} = scope),
    do: Scope.run(scope, fn -> Repo.get_by(Settings, tenant_id: tid) end) || Settings.new(tid)

  def change_settings(%Settings{} = settings, attrs \\ %{}),
    do: Settings.changeset(settings, attrs)

  @doc "Saves them, audited. `{:error, :no_reach}` without Reach in the plan."
  def put_settings(%Scope{kind: :tenant, tenant_id: tid} = scope, attrs, actor) do
    if plan?(tid) do
      cs =
        scope
        |> settings()
        |> Settings.changeset(attrs)
        |> own_number(scope)
        |> number(scope, :test_number)

      Scope.run(scope, fn -> save_settings(cs, actor) end)
    else
      {:error, :no_reach}
    end
  end

  defp save_settings(cs, actor) do
    with {:ok, saved} <- Repo.insert_or_update(cs) do
      Core.audit(actor, "reach.settings", saved, cs)
      {:ok, saved}
    end
  end

  ## Numbers not to call again (QPBX.Reach.OptOut)

  def list_opt_outs(%Scope{kind: :tenant, tenant_id: tid} = scope),
    do:
      Scope.run(scope, fn ->
        Repo.all(
          from o in OptOut, where: o.tenant_id == ^tid, order_by: [desc: o.inserted_at, asc: o.id]
        )
      end)

  def change_opt_out(attrs \\ %{}), do: OptOut.changeset(%OptOut{}, attrs)

  @doc """
  Adds a number (as dialled or E.164), audited; `source`: `menu`, `portal` or `api`. One already
  there is returned as it is.
  """
  def add_opt_out(%Scope{kind: :tenant, tenant_id: tid} = scope, attrs, source, actor) do
    cs = %OptOut{tenant_id: tid, source: source} |> OptOut.changeset(attrs) |> number(scope)

    Scope.run(scope, fn -> insert_opt_out(cs, actor) end)
  end

  defp insert_opt_out(cs, actor) do
    with {:ok, added} <- Repo.insert(cs, on_conflict: :nothing) do
      saved = Repo.get_by!(OptOut, tenant_id: added.tenant_id, number: added.number)
      new = %{number: saved.number, source: saved.source}
      if saved.id == added.id, do: Core.audit(actor, "reach.opt_out", saved, new)
      {:ok, saved}
    end
  end

  @doc "Takes a number off the list, audited: it can be called again."
  def remove_opt_out(%Scope{kind: :tenant, tenant_id: tid} = scope, id, actor) do
    Scope.run(scope, fn ->
      case Repo.get_by(OptOut, id: id, tenant_id: tid) do
        nil ->
          {:error, :not_found}

        opt_out ->
          Core.audit(actor, "reach.opt_out_removed", opt_out, %{number: opt_out.number})
          Repo.delete(opt_out)
      end
    end)
  end

  ## For call control: the calls to place (QPBX.Reach.Queue)

  defdelegate due_tenants(now), to: Queue
  defdelegate dialling(), to: Queue
  defdelegate dialling(tenant_id), to: Queue
  defdelegate take(tenant, limits, room, now), to: Queue
  defdelegate month(tenant, now), to: Queue
  defdelegate put_back(id), to: Queue

  @doc "For call control: a call still to be placed, or nil."
  def waiting(id) do
    case Repo.get(Call, id) do
      %Call{status: "waiting"} = call -> call
      _ -> nil
    end
  end

  @doc "For call control: calls handed to be dialled, not done and unchanged since `before`."
  def open(before) do
    Repo.all(
      from c in Call, where: c.status != "done" and is_nil(c.due_at) and c.updated_at < ^before
    )
  end

  @doc """
  For call control: a step of the call, stored and announced (`QPBX.Events.ReachEvent`).

  - `:placed`: rings
  - `:answered` with `%{call_id: id}`
  - `:key` with `%{ivr_id, menu, key, valid}`: pressed in a menu
  - `:connected` with `%{target: target}` (as in `QPBX.Events.CallEvent`)
  - `:ended` with `%{outcome, reason}`; one to be tried again (the company's `retries`) waits
    instead, and nothing is announced

  Nothing happens for a call that is done or gone.
  """
  def step(id, type, data \\ %{}) do
    case Repo.get(Call, id) do
      %Call{status: status} = call when status != "done" ->
        {:ok, step(call, Queue.retry(call, type, data), type, data)}

      _ ->
        :ok
    end
  end

  defp step(call, nil, type, data) do
    call = call |> Ecto.Changeset.change(changes(type, data, call)) |> Repo.update!()
    announce(call, type, data)
    call
  end

  defp step(call, again, _type, _data) do
    call = call |> Ecto.Changeset.change(again) |> Repo.update!()
    changed(call)
    call
  end

  defp changes(:placed, _, _), do: %{status: "ringing", placed_at: now(), due_at: nil}

  defp changes(:answered, %{call_id: id}, _),
    do: %{status: "answered", answered_at: now(), call_id: id}

  defp changes(:key, key, call),
    do: %{keys: call.keys ++ [Map.new(key, fn {k, v} -> {to_string(k), v} end)]}

  defp changes(:connected, _, _), do: %{}

  defp changes(:ended, %{outcome: outcome, reason: reason}, call),
    do: ended(call, to_string(outcome), reason)

  @doc false
  # One refused when it was to be dialled never rang: that try does not count.
  def ended(call, outcome, reason) do
    tried = if outcome == "refused", do: Queue.untried(call), else: call.tried_at

    %{
      status: "done",
      outcome: outcome,
      reason: reason,
      due_at: nil,
      tried_at: tried,
      tried_outcomes: Queue.tried_outcomes(call, tried, outcome),
      ended_at: now()
    }
  end

  defp announce(call, type, data) do
    QPBX.Events.publish(%ReachEvent{
      type: to_string(type),
      tenant_id: call.tenant_id,
      reach_call_id: call.id,
      external_id: call.external_id,
      call_id: call.call_id,
      number: call.number,
      from_number: call.from_number,
      ivr_id: call.ivr_id,
      key: if(type == :key, do: data),
      target: data[:target],
      outcome: call.outcome,
      reason: call.reason,
      keys: call.keys,
      test: call.test,
      at: DateTime.utc_now()
    })

    changed(call)
  end

  @doc false
  def changed(call),
    do: QPBX.Events.publish(%ReachCallChanged{tenant_id: call.tenant_id, reach_call_id: call.id})

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)
end
