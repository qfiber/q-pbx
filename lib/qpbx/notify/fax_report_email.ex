defmodule QPBX.Notify.FaxReportEmail do
  @moduledoc "Oban worker: tells whoever sent a fax how it went (sent, or failed and why)."
  use Oban.Worker, queue: :notify, max_attempts: 10
  use Gettext, backend: QPBX.Notify.Gettext
  import Swoosh.Email
  alias QPBX.Notify.{EmailTemplates, Mail}

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    with {:ok, _} <- Mail.deliver(build(args), args["tenant_id"]), do: :ok
  end

  def build(%{"locale" => locale} = a) do
    m =
      Gettext.with_locale(QPBX.Notify.Gettext, locale, fn ->
        EmailTemplates.render(
          "fax_report",
          locale,
          %{
            to: a["to"],
            status: a["status"],
            pages: a["pages"],
            attempts: a["attempts"],
            reason: reason(a["reason"]),
            at: a["at"],
            timezone: a["timezone"],
            tenant_id: a["tenant_id"]
          },
          tone: if(a["sent"], do: :ok, else: :danger)
        )
      end)

    new()
    |> to(a["email"])
    |> from(Mail.sender(a["tenant_id"]))
    |> header("Auto-Submitted", "auto-generated")
    |> subject(m.subject)
    |> Mail.body(m)
  end

  # How a call ended, in words; what a fax machine or the carrier said stays as it came.
  defp reason("OK"), do: gettext("received by the other side")
  defp reason(r) when r in ~w(USER_BUSY CALL_REJECTED), do: gettext("the line was busy")

  defp reason(r) when r in ~w(NO_ANSWER NO_USER_RESPONSE ORIGINATOR_CANCEL),
    do: gettext("nobody answered")

  defp reason("UNALLOCATED_NUMBER"), do: gettext("the number does not exist")
  defp reason(r) when r in [nil, ""], do: gettext("no reason was given")
  defp reason(r), do: r
end
