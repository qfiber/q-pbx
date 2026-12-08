defmodule QPBX.Notify.FaxReportEmail do
  @moduledoc "Oban worker: tells whoever sent a fax how it went (sent, or failed and why)."
  use Oban.Worker, queue: :notify, max_attempts: 10
  import Swoosh.Email
  alias QPBX.Notify.{EmailTemplates, Mail}

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    with {:ok, _} <- Mail.deliver(build(args), args["tenant_id"]), do: :ok
  end

  def build(%{"locale" => locale} = a) do
    m =
      Gettext.with_locale(QPBX.Notify.Gettext, locale, fn ->
        EmailTemplates.render("fax_report", locale, %{
          to: a["to"],
          status: a["status"],
          pages: a["pages"],
          attempts: a["attempts"],
          reason: a["reason"],
          at: a["at"],
          timezone: a["timezone"]
        })
      end)

    new()
    |> to(a["email"])
    |> from(Mail.sender(a["tenant_id"]))
    |> subject(m.subject)
    |> Mail.body(m)
  end
end
