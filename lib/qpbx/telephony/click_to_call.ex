defmodule QPBX.Telephony.ClickToCall do
  @moduledoc """
  Click-to-call and control of live calls (tenant scope; a platform scope lists and hangs up
  any tenant's).

  Click-to-call rings the extension's devices first, showing the target. When one answers,
  FreeSWITCH parks the leg and a call process starts for it as a call from that extension
  (its device login) to the target: routing, call admission, records and `call.*` events are
  those of any call the phone would have dialled. Not answered within `click_ring_seconds` (the company's call settings): nothing more
  happens (FreeSWITCH reports the failed job and it is logged).

  Hang up and blind transfer act on a live call by its `call_id` (the caller's channel), only
  within its tenant. A transfer moves the caller's side to a new destination; the other side
  is released.
  """
  alias QPBX.Core
  alias QPBX.Core.Scope
  alias QPBX.Telephony.{Cache, Calls, Router}
  alias QPBX.Telephony.Call.Emergency
  alias QPBX.Telephony.ESL.Connection

  # Extension numbers, E.164 numbers and feature codes (with an extension after one); nothing
  # else reaches FreeSWITCH.
  @target ~r/\A(\+?[0-9]{2,20}|[*#][0-9*#]{1,15})\z/

  @doc """
  Rings the extension, then calls `to` from it. `{:ok, call_id}` once its phones ring
  (`call_id` is the id of the call's events), or `{:error, reason}`: `:not_found`,
  `:no_devices`, `:bad_target`, `:not_connected`.
  """
  def originate(%Scope{kind: :tenant, tenant_id: tid} = scope, ext_id, to, actor, extra \\ []) do
    to = target(scope, to)

    with true <- is_binary(to) || {:error, :bad_target},
         %{} = t <- Cache.tenant(tid) || {:error, :not_found},
         {:ok, legs, login} <- Router.click_legs(t, ext_id) do
      ring = Cache.settings(t).click_ring_seconds
      extra = [qpbx_auth_user: login, originate_timeout: ring] ++ extra
      ring_legs(scope, legs, to, actor, extra, %{extension_id: ext_id})
    end
  end

  # Rings the dial string `legs`; the one that answers calls `to` as a call from its device.
  defp ring_legs(%Scope{tenant_id: tid}, legs, to, actor, extra, audit) do
    call_id = Ecto.UUID.generate()

    vars =
      Keyword.merge(
        [
          origination_uuid: call_id,
          origination_caller_id_number: to,
          origination_caller_id_name: to,
          qpbx_call: "true",
          qpbx_source: "device",
          qpbx_tenant: tid,
          qpbx_destination: to
        ],
        extra
      )
      |> Enum.map_join(",", fn {k, v} -> "#{k}=#{v}" end)

    with {:ok, host} <- QPBX.Telephony.Media.pick(),
         {:ok, _} <- Connection.bgapi(host, "originate {#{vars}}#{legs} &park()") do
      Core.audit(
        actor,
        "call.originate",
        nil,
        Map.merge(audit, %{tenant_id: tid, to: to, call_id: call_id})
      )

      {:ok, call_id}
    end
  end

  @doc "The tenant's live calls (summaries); a reseller's companies' or every tenant's for its or a platform scope, oldest first."
  def list(%Scope{kind: :tenant, tenant_id: tid}),
    do: Calls.summaries() |> Enum.filter(&(&1.tenant_id == tid)) |> oldest_first()

  def list(%Scope{kind: :reseller} = scope) do
    ids = MapSet.new(Core.list_reseller_tenants(scope), & &1.id)
    Calls.summaries() |> Enum.filter(&(&1.tenant_id in ids)) |> oldest_first()
  end

  def list(%Scope{kind: :platform}), do: oldest_first(Calls.summaries())

  defp oldest_first(calls), do: Enum.sort_by(calls, & &1.started_at, DateTime)

  @doc """
  Listen, whisper or barge-in from the portal or the API (#51, company admins): rings the
  supervisor's extension `ext_id`; answered, it listens to extension `number`'s call in `mode`
  (`QPBX.Telephony.Listen`) without needing its `may_listen`. As `originate/4`, and
  `{:error, :bad_target}` for a mode or number that is not one.
  """
  def listen(%Scope{kind: :tenant} = scope, ext_id, number, mode, actor) do
    if mode in QPBX.Telephony.Listen.modes() and QPBX.Core.Formats.short_number?(number),
      do:
        originate(scope, ext_id, Core.feature_codes(scope)[mode] <> number, actor,
          qpbx_listen: "true"
        ),
      else: {:error, :bad_target}
  end

  def hangup(%Scope{} = scope, call_id, actor) do
    with {:ok, call} <- controllable(scope, call_id),
         # uuid_kill, not a hangup message: FreeSWITCH queues messages behind the running
         # application (the bridge of a live call).
         {:ok, _} <- Connection.api(call.call_id, "uuid_kill #{call.call_id} NORMAL_CLEARING") do
      Core.audit(actor, "call.hangup", nil, %{tenant_id: call.tenant_id, call_id: call.call_id})
      :ok
    end
  end

  @doc "Blind transfer of the caller's side to `to` (an extension, a number or a feature code)."
  def transfer(%Scope{kind: :tenant} = scope, call_id, to, actor) do
    to = target(scope, to)

    with true <- is_binary(to) || {:error, :bad_target},
         {:ok, call} <- controllable(scope, call_id),
         {:ok, _} <-
           Connection.api(call.call_id, "uuid_transfer #{call.call_id} #{to} XML public") do
      Core.audit(actor, "call.transfer", nil, %{
        tenant_id: call.tenant_id,
        call_id: call.call_id,
        to: to
      })

      :ok
    end
  end

  @doc """
  Starts or stops recording a live call of the tenant whose rule is "on demand":
  `{:ok, %{recording: boolean}}`, or an error.
  """
  def record(%Scope{kind: :tenant} = scope, call_id, want, actor) when want in [:start, :stop] do
    with {:ok, call} <- live(scope, call_id),
         {:ok, on} <- Calls.record(call.call_id, want) do
      Core.audit(actor, "call.record", nil, %{
        tenant_id: call.tenant_id,
        call_id: call.call_id,
        recording: on
      })

      {:ok, %{recording: on}}
    else
      :none -> {:error, :not_found}
      error -> error
    end
  end

  # Nobody but its own parties ends or moves an emergency call.
  defp controllable(scope, call_id) do
    with {:ok, call} <- live(scope, call_id),
         do: if(Emergency.private?(call), do: {:error, :emergency_call}, else: {:ok, call})
  end

  defp live(%Scope{kind: :platform}, call_id) do
    case Calls.summary(call_id) do
      %{} = call -> {:ok, call}
      nil -> {:error, :not_found}
    end
  end

  defp live(%Scope{tenant_id: tid}, call_id) do
    case Calls.summary(call_id) do
      %{tenant_id: ^tid} = call -> {:ok, call}
      _ -> {:error, :not_found}
    end
  end

  # An extension number or E.164 as given; other forms through the tenant's number rule.
  defp target(scope, to) when is_binary(to) do
    to = String.replace(to, ~r/[\s\-().]/, "")

    cond do
      not Regex.match?(@target, to) -> nil
      String.starts_with?(to, "+") or String.starts_with?(to, "*") or byte_size(to) <= 6 -> to
      true -> local(scope, to)
    end
  end

  defp target(_, _), do: nil

  defp local(scope, to) do
    case Core.to_e164(scope, to) do
      {:ok, e164} -> e164
      _ -> to
    end
  end
end
