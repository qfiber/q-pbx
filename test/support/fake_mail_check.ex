defmodule QPBX.Fax.FakeMailCheck do
  @moduledoc """
  Tests: the "message" is JSON with the verdict itself (`from`, `spf`, `dkim_to`, `temporary`, `automatic`,
  `files` as `[[name, text]]`, `other`, or `refused`). The real check has its own tests
  (`scripts/test/mail_check_test.py`).
  """
  @behaviour QPBX.Fax.MailCheck

  @proven %{
    "message_id" => "<1@acme.test>",
    "spf" => false,
    "temporary" => false,
    "automatic" => false,
    "files" => [["a.pdf", "%PDF-1.4 page"]],
    "other" => []
  }

  @impl true
  def check(message, _ip, _helo, _envelope) do
    case Jason.decode!(message) do
      %{"refused" => text} ->
        {:error, {:refused, text}}

      %{"crash" => text} = m ->
        {:error, {:mail_check, m["code"] || 1, text}}

      m ->
        m = Map.merge(@proven, m)
        files = for [n, text] <- m["files"], do: {n, text}

        {:ok,
         %{
           from: m["from"],
           message_id: m["message_id"],
           spf: m["spf"],
           dkim_to: m["dkim_to"],
           temporary: m["temporary"],
           automatic: m["automatic"],
           files: files,
           other: m["other"]
         }}
    end
  end
end
