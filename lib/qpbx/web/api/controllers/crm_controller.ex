defmodule QPBX.Web.Api.CrmController do
  @moduledoc """
  The company's HubSpot connection (tenant keys, `QPBX.Integrations.Crm`): its state, the
  service key (write-only, checked with HubSpot when saved), on or off, a test, removing it, and
  the latest calls logged. Changing it needs the plan's `crm` feature (422 `not_in_plan`).
  """
  use QPBX.Web, :api_controller
  alias QPBX.Integrations

  @tag "CRM"
  @provider "hubspot"
  @out %{
    "x-name": "CrmConnection",
    type: "object",
    properties: %{
      provider: %{type: "string"},
      enabled: %{type: "boolean"},
      key_set: %{type: "boolean"},
      paused_at: %{type: ["string", "null"], format: "date-time"},
      last_error: %{type: ["string", "null"]},
      last_ok_at: %{type: ["string", "null"], format: "date-time"}
    }
  }

  def operation(:show),
    do:
      op(@tag, "The company's HubSpot connection (404 when there is none)", "read", :tenant,
        response: @out
      )

  def operation(:update),
    do:
      op(
        @tag,
        "Connect or change it: key (a HubSpot service key that may read and write contacts and calls; checked with HubSpot first, empty keeps the saved one), enabled. Saving resumes a paused connection.",
        "write",
        :tenant,
        body: %{
          "x-name": "CrmConnectionInput",
          type: "object",
          properties: %{key: %{type: "string"}, enabled: %{type: "boolean"}}
        },
        response: @out
      )

  def operation(:delete),
    do: op(@tag, "Remove it: calls are no longer logged", "write", :tenant, response: nil)

  def operation(:test),
    do:
      op(
        @tag,
        "Check the saved key with HubSpot now (204, or 502 with HubSpot's reason)",
        "write",
        :tenant,
        response: nil
      )

  def operation(:calls),
    do:
      op(@tag, "The latest 50 calls logged, newest first", "read", :tenant,
        response:
          objects(%{
            "x-name": "CrmCall",
            type: "object",
            properties: %{
              call_id: %{type: "string"},
              status: %{type: "string", enum: ~w(pending logged failed skipped)},
              direction: %{type: "string"},
              number: %{type: ["string", "null"]},
              contact_id: %{type: ["string", "null"]},
              crm_id: %{type: ["string", "null"]},
              error: %{type: ["string", "null"]},
              created_at: %{type: "string", format: "date-time"}
            }
          })
      )

  def show(conn, _) do
    case Integrations.get_crm(scope(conn), @provider) do
      nil -> reply(conn, nil)
      c -> data(conn, view(c))
    end
  end

  def update(conn, params) do
    attrs = %{"token" => params["key"], "enabled" => Map.get(params, "enabled", true)}

    with {:ok, c} <- Integrations.put_crm(scope(conn), @provider, attrs, actor(conn)),
         do: data(conn, view(c))
  end

  def delete(conn, _) do
    case Integrations.get_crm(scope(conn), @provider) do
      nil -> reply(conn, nil)
      c -> reply(conn, Integrations.delete_crm(scope(conn), c, actor(conn)), 204)
    end
  end

  def test(conn, _) do
    case Integrations.test_crm(scope(conn), @provider) do
      :ok -> send_resp(conn, 204, "")
      {:error, reason} -> reply(conn, {:error, {:bad_gateway, reason}})
    end
  end

  def calls(conn, _) do
    case Integrations.get_crm(scope(conn), @provider) do
      nil -> reply(conn, nil)
      c -> whole_list(conn, Enum.map(Integrations.crm_calls(scope(conn), c), &call/1))
    end
  end

  defp view(c),
    do: %{
      provider: c.provider,
      enabled: c.enabled,
      key_set: c.token != nil,
      paused_at: c.paused_at,
      last_error: c.last_error,
      last_ok_at: c.last_ok_at
    }

  defp call(c),
    do: %{
      call_id: c.call_id,
      status: c.status,
      direction: c.call["direction"],
      number: c.call["number"],
      contact_id: c.contact_id,
      crm_id: c.crm_id,
      error: c.error,
      created_at: c.inserted_at
    }
end
