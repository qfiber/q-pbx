defmodule QPBX.Notify.SetupLinkEmail do
  @moduledoc """
  Oban worker that emails an account setup link. The link is a password for the account
  until it is used, so the job holds it encrypted (`seal/1`), never as text.
  """
  use Oban.Worker, queue: :notify, max_attempts: 10
  import Swoosh.Email
  alias QPBX.Core.Vault
  alias QPBX.Notify.{EmailTemplates, Mail}

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"sealed_url" => sealed} = args}),
    do: send_link(args, sealed |> Base.decode64!() |> Vault.decrypt!())

  # Jobs queued before links were sealed.
  def perform(%Oban.Job{args: %{"url" => url} = args}), do: send_link(args, url)

  @doc "The link encrypted with the master key, as text for the job's arguments."
  def seal(url), do: url |> Vault.encrypt!() |> Base.encode64()

  defp send_link(%{"email" => email, "name" => name, "locale" => locale} = args, url) do
    tid = args["tenant_id"]

    # A job of an older release names no kind.
    kind = args["kind"] || "setup_link"

    case email |> build(name, locale, url, tid, kind) |> Mail.deliver(tid) do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  def build(email, name, locale, url, tenant_id \\ nil, kind \\ "setup_link") do
    m = EmailTemplates.render(kind, locale, %{name: name, url: url, tenant_id: tenant_id})

    new()
    |> to({name, email})
    |> from(Mail.sender(tenant_id))
    |> subject(m.subject)
    |> Mail.body(m)
  end
end
