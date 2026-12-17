defmodule QPBX.Notify.FaxEmail do
  @moduledoc """
  Oban worker: emails a received fax to one recipient, the PDF attached. The job holds the
  storage key only; the document is decrypted while the email is built.
  """
  use Oban.Worker, queue: :notify, max_attempts: 10
  import Swoosh.Email
  alias QPBX.Notify.{EmailTemplates, Mail}

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    with {:ok, email} <- build(args),
         {:ok, _} <- Mail.deliver(email, args["tenant_id"]) do
      :ok
    else
      # The fax was deleted before the email went out: nothing to send.
      {:error, :enoent} -> :discard
      {:error, reason} -> {:error, reason}
    end
  end

  def build(%{"locale" => locale} = a) do
    with {:ok, pdf} <- QPBX.Storage.get(a["file_key"]) do
      m =
        Gettext.with_locale(QPBX.Notify.Gettext, locale, fn ->
          EmailTemplates.render("fax_received", locale, %{
            box: a["box"],
            sender: a["sender"],
            pages: a["pages"],
            at: a["at"],
            timezone: a["timezone"],
            tenant_id: a["tenant_id"]
          })
        end)

      {:ok,
       new()
       |> to(a["email"])
       |> from(Mail.sender(a["tenant_id"]))
       |> subject(m.subject)
       |> Mail.body(m)
       |> attachment(
         Swoosh.Attachment.new({:data, pdf},
           filename: "fax-#{a["fax_id"]}.pdf",
           content_type: "application/pdf"
         )
       )}
    end
  end
end
