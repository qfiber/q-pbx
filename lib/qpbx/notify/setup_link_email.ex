defmodule QPBX.Notify.SetupLinkEmail do
  @moduledoc "Oban worker that emails an account setup link."
  use Oban.Worker, queue: :notify, max_attempts: 10
  import Swoosh.Email
  alias QPBX.Notify.{EmailTemplates, Mail}

  @impl Oban.Worker
  def perform(%Oban.Job{
        args: %{"email" => email, "name" => name, "locale" => locale, "url" => url}
      }) do
    case email |> build(name, locale, url) |> Mail.deliver() do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  def build(email, name, locale, url) do
    m = EmailTemplates.render("setup_link", locale, %{name: name, url: url})

    new()
    |> to({name, email})
    |> from(Mail.sender())
    |> subject(m.subject)
    |> text_body(m.text)
    |> html_body(m.html)
  end
end
