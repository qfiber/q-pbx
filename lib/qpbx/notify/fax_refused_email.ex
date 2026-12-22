defmodule QPBX.Notify.FaxRefusedEmail do
  @moduledoc """
  Oban worker: tells whoever emailed a document to a fax address why it was not faxed. Only
  senders whose address is proven, and a few times a day (`QPBX.Fax.MailGuard`). The
  words are the email `fax_refused_<reason>`, which a platform admin can change.
  """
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
        # `detail`: the address or the file the reason is about.
        EmailTemplates.render("fax_refused_" <> a["reason"], locale, %{
          to: a["to"],
          address: a["detail"],
          file: a["detail"],
          tenant_id: a["tenant_id"]
        })
      end)

    new()
    |> to(a["email"])
    |> from(Mail.sender(a["tenant_id"]))
    # No vacation reply answers it (RFC 3834).
    |> header("Auto-Submitted", "auto-replied")
    |> subject(m.subject)
    |> Mail.body(m)
  end
end
