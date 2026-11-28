defmodule QPBX.Web.Api.EmailTemplateController do
  @moduledoc """
  The emails the platform sends (platform keys): each kind's subject and text per language,
  reworded or back to the built-in text.
  """
  use QPBX.Web, :api_controller
  alias QPBX.Notify

  @template %{
    "x-name": "EmailTemplate",
    type: "object",
    properties: %{
      kind: %{type: "string", enum: Notify.email_kinds()},
      locale: %{type: "string"},
      subject: %{type: "string"},
      body: %{type: "string", description: "plain text; placeholders in braces, e.g. {name}"},
      edited: %{type: "boolean", description: "false: the built-in text"},
      placeholders: %{type: "array", items: %{type: "string"}},
      required: %{type: "array", items: %{type: "string"}}
    }
  }

  def operation(:index),
    do:
      op("Emails", "Every email in every language, as sent now", "read", :platform,
        response: {:list, @template}
      )

  def operation(:update),
    do:
      op("Emails", "Reword an email in a language", "admin", :platform,
        body: %{
          "x-name": "EmailTemplateInput",
          type: "object",
          required: ["subject", "body"],
          properties: %{subject: %{type: "string"}, body: %{type: "string"}}
        },
        response: @template
      )

  def operation(:delete),
    do: op("Emails", "Back to the built-in text", "admin", :platform, response: nil)

  def index(conn, _), do: data(conn, Enum.map(Notify.list_email_templates(), &with_names/1))

  def update(conn, %{"kind" => kind, "locale" => locale} = params) do
    attrs = Map.take(params, ["subject", "body"])

    with {:ok, _} <- Notify.save_email_template(kind, locale, attrs, conn.assigns.api_key) do
      data(
        conn,
        Enum.find(Notify.list_email_templates(), &(&1.kind == kind and &1.locale == locale))
        |> with_names()
      )
    end
  end

  def delete(conn, %{"kind" => kind, "locale" => locale}),
    do: reply(conn, Notify.reset_email_template(kind, locale, conn.assigns.api_key))

  defp with_names(t),
    do:
      Map.merge(t, %{
        placeholders: Notify.email_placeholders(t.kind),
        required: Notify.email_required(t.kind)
      })
end
