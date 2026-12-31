defmodule QPBX.Telephony.FaxSend do
  @moduledoc """
  Oban worker (queue `fax`): one try at sending a fax (`QPBX.Fax`'s sent fax). The fax area
  makes the TIFF (`QPBX.Fax.prepare/1`); this places the call (`QPBX.Telephony.FaxDial`) and
  hands back the result (`QPBX.Fax.outcome/2`), which says whether to try again later: then a
  new job is scheduled after the fax box's interval.
  """
  # A second attempt only for a try cut off with its app server (Oban's Lifeline puts it back);
  # failed calls are retried by new jobs, at the fax box's interval.
  use Oban.Worker, queue: :fax, max_attempts: 2
  require Logger
  alias QPBX.Telephony.FaxDial

  @impl Oban.Worker
  # sobelow_skip ["Traversal.FileModule"]
  # The path is the one QPBX.Fax.prepare/1 made in the temporary folder.
  def perform(%Oban.Job{args: %{"fax_id" => id}}) do
    case QPBX.Fax.prepare(id) do
      # Its company moves to another cell: sent there, or here when it stays.
      {:error, :moving} -> {:snooze, 60}
      prepared -> send_it(id, prepared)
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  defp send_it(id, prepared) do
    result =
      case prepared do
        {:ok, job} ->
          try do
            FaxDial.run(job)
          after
            File.rm(job.path)
          end

        {:error, :gone} ->
          nil

        {:error, reason} ->
          %{status: :refused, result_text: refusal(reason)}
      end

    with %{} <- result,
         {:retry, seconds} <- QPBX.Fax.outcome(id, result) do
      %{fax_id: id} |> new(schedule_in: seconds) |> Oban.insert()
    end

    :ok
  end

  defp refusal(:page_limit), do: "the plan's fax pages for this month are used up"
  defp refusal(reason), do: "the document could not be made a fax: #{inspect(reason)}"

  @doc "Queues the first try of a fax the fax area accepted."
  def queue(fax_id), do: %{fax_id: fax_id} |> new() |> Oban.insert()
end
