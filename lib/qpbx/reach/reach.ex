defmodule QPBX.Reach do
  @moduledoc """
  Public API of Reach (#40): calls the system places for a company, whose own software asks for
  them; whoever answers gets one of the company's menus. This area keeps the calls, checks what
  is asked and records what came of it; call control places them (`QPBX.Telephony.reach_call/3`).
  See `lib/qpbx/reach/README.md`.
  """
  use Boundary, deps: [QPBX.Core, QPBX.Events, QPBX.Repo], exports: [Call]

  import Ecto.Query, only: [from: 2]
  import Ecto.Changeset, only: [add_error: 3, get_change: 2, put_change: 3]
  alias QPBX.Core
  alias QPBX.Core.Scope
  alias QPBX.Events.ReachEvent
  alias QPBX.Reach.Call
  alias QPBX.Repo

  @doc """
  Takes a company's call (`Call`'s fields: `number` as dialled or E.164, `ivr_id`, and
  optionally `from_number`, `prompt_id`, `ring_seconds`, `external_id`), not placed yet.
  `{:ok, call}`, `{:error, :no_reach}` (not in the plan) or a changeset.
  """
  def submit(%Scope{kind: :tenant, tenant_id: tid} = scope, attrs, actor) do
    if plan?(tid) do
      cs =
        %Call{tenant_id: tid}
        |> Call.changeset(attrs)
        |> number(scope)
        |> menu(scope)
        |> from_number(scope)

      Scope.run(scope, fn -> insert(cs, actor) end)
    else
      {:error, :no_reach}
    end
  end

  defp insert(cs, actor) do
    with {:ok, call} <- Repo.insert(cs) do
      Core.audit(actor, "reach.call", call, %{to: call.number, ivr_id: call.ivr_id})
      {:ok, call}
    end
  end

  defp plan?(tid), do: Core.plan_feature?(Core.get_tenant(tid), "reach")

  defp number(cs, scope) do
    with to when is_binary(to) <- get_change(cs, :number),
         {:ok, e164} <- Core.to_e164(scope, to) do
      put_change(cs, :number, e164)
    else
      nil -> cs
      :error -> add_error(cs, :number, "is not a number that can be called")
    end
  end

  defp menu(cs, scope) do
    id = get_change(cs, :ivr_id)

    if is_nil(id) or Enum.any?(Core.list_ivrs(scope), &(&1.id == id)),
      do: cs,
      else: add_error(cs, :ivr_id, "is not this organization's")
  end

  # One of the company's own numbers, else its first.
  defp from_number(cs, scope) do
    own = scope |> Core.list_dids() |> Enum.map(& &1.number) |> Enum.sort()

    case get_change(cs, :from_number) do
      nil ->
        put_change(cs, :from_number, List.first(own))

      typed ->
        with {:ok, e164} <- Core.to_e164(scope, typed), true <- e164 in own do
          put_change(cs, :from_number, e164)
        else
          _ -> add_error(cs, :from_number, "is not this organization's")
        end
    end
  end

  @doc "For call control: a call still to be placed, or nil."
  def waiting(id) do
    case Repo.get(Call, id) do
      %Call{status: "waiting"} = call -> call
      _ -> nil
    end
  end

  @doc "For call control: calls not done and unchanged since `before`."
  def open(before) do
    Repo.all(from c in Call, where: c.status != "done" and c.updated_at < ^before)
  end

  @doc """
  For call control: a step of the call, stored and announced (`QPBX.Events.ReachEvent`).

  - `:placed`: rings
  - `:answered` with `%{call_id: id}`
  - `:key` with `%{ivr_id, menu, key, valid}`: pressed in a menu
  - `:connected` with `%{target: target}` (as in `QPBX.Events.CallEvent`)
  - `:ended` with `%{outcome, reason}`

  Nothing happens for a call that is done or gone.
  """
  def step(id, type, data \\ %{}) do
    case Repo.get(Call, id) do
      %Call{status: status} = call when status != "done" ->
        call = call |> Ecto.Changeset.change(changes(type, data, call)) |> Repo.update!()
        announce(call, type, data)
        {:ok, call}

      _ ->
        :ok
    end
  end

  defp changes(:placed, _, _), do: %{status: "ringing", placed_at: now()}

  defp changes(:answered, %{call_id: id}, _),
    do: %{status: "answered", answered_at: now(), call_id: id}

  defp changes(:key, key, call),
    do: %{keys: call.keys ++ [Map.new(key, fn {k, v} -> {to_string(k), v} end)]}

  defp changes(:connected, _, _), do: %{}

  defp changes(:ended, %{outcome: outcome, reason: reason}, _),
    do: %{status: "done", outcome: to_string(outcome), reason: reason, ended_at: now()}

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
      at: DateTime.utc_now()
    })
  end

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)
end
