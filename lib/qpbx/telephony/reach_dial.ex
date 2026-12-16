defmodule QPBX.Telephony.ReachDial do
  @moduledoc """
  Oban worker (queue `reach`, on the cell's leader): places one of `QPBX.Reach`'s calls. The
  number goes the way a phone's call does (`QPBX.Telephony.Placed`). Answered: the
  call process takes over (`QPBX.Telephony.Call.Reach`). A test call (#45) to one of the company's extensions rings its
  phones instead, as an internal call.
  """
  # Never placed twice: a job cut off with its server is not run again.
  use Oban.Worker, queue: :reach, max_attempts: 1
  require Logger
  alias QPBX.Reach
  alias QPBX.Telephony.{Placed, Prompts}

  @doc """
  Takes a company's call (`QPBX.Reach.submit/3`; the recording must be its own). `ReachPlacer` has
  it dialled when the company's rules let it.
  """
  def submit(scope, attrs, actor) do
    with :ok <- not_emergency(scope, attrs["number"]),
         :ok <- own_prompt(scope, attrs["prompt_id"]),
         do: Reach.submit(scope, attrs, actor)
  end

  defp not_emergency(scope, number) when is_binary(number) do
    if Placed.emergency?(number, QPBX.Core.number_rule(scope)),
      do: invalid(:number, "is an emergency number"),
      else: :ok
  end

  defp not_emergency(_scope, _), do: :ok

  defp own_prompt(_scope, nil), do: :ok

  defp own_prompt(scope, id) do
    with {:ok, id} <- Ecto.UUID.cast(id), %{} <- Prompts.get(scope, id) do
      :ok
    else
      _ -> invalid(:prompt_id, "is not this organization's")
    end
  end

  defp invalid(field, message),
    do:
      {:error,
       %Reach.Call{} |> Ecto.Changeset.change() |> Ecto.Changeset.add_error(field, message)}

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"reach_id" => id}}) do
    with %Reach.Call{} = call <- Reach.waiting(id) do
      case Placed.dial(placed(call)) do
        # The call process tells the rest.
        :answered -> :ok
        :full -> Reach.put_back(id)
        {outcome, reason} -> Reach.step(id, :ended, %{outcome: outcome, reason: reason})
      end
    end

    :ok
  end

  defp placed(call) do
    %{
      id: call.id,
      tenant_id: call.tenant_id,
      number: call.number,
      from: call.from_number,
      ring_seconds: call.ring_seconds,
      # shortcut: a sleeping mobile app is not woken (it rings only while connected), wake it with
      # PushWake as a wake-up call does when companies test that way.
      extension: call.test,
      label: "Reach",
      vars: [
        qpbx_reach: call.id,
        qpbx_reach_ivr: call.ivr_id,
        qpbx_reach_prompt: call.prompt_id
      ],
      dialling: fn -> Reach.step(call.id, :placed) end
    }
  end
end
