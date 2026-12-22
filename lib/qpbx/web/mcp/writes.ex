defmodule QPBX.Web.Mcp.Writes do
  @moduledoc """
  The MCP server's tools that change things (#66), for company keys with `write` (or `calls`
  for call control; `admin` for recording rules): each one a `/v1` request run inside the app
  with the caller's key (`QPBX.Web.Mcp.Request`). Everyday changes apply at once; the risky
  ones (who may call where, how incoming calls are screened, what is recorded) wait for a
  company admin (`QPBX.Core.AgentChanges`), and every change waits when the company chose so.
  The input schema is the endpoint's path parameters and body, plus `reason`.
  """
  alias QPBX.Core
  alias QPBX.Core.ApiKey
  alias QPBX.Web.Api
  alias QPBX.Web.Mcp.Request

  # name, method, path, controller and action, :now or :approval.
  @tools [
    {"set_number_destination", :put, "/v1/numbers/:id/destination",
     {Api.NumberController, :destination}, :now},
    {"update_ivr", :patch, "/v1/ivrs/:id", {Api.IvrController, :update}, :now},
    {"update_time_condition", :patch, "/v1/time-conditions/:id",
     {Api.TimeConditionController, :update}, :now},
    {"override_time_condition", :post, "/v1/time-conditions/:id/override",
     {Api.TimeConditionController, :override}, :now},
    {"add_holiday", :post, "/v1/holidays", {Api.TimeConditionController, :create_holiday}, :now},
    {"update_ring_group", :patch, "/v1/ring-groups/:id", {Api.RingGroupController, :update},
     :now},
    {"update_extension", :patch, "/v1/extensions/:id", {Api.ExtensionController, :update}, :now},
    {"set_mailbox", :put, "/v1/extensions/:extension_id/mailbox",
     {Api.VoicemailController, :put_mailbox}, :now},
    {"place_call", :post, "/v1/calls", {Api.LiveCallController, :create}, :now},
    {"transfer_call", :post, "/v1/calls/:id/transfer", {Api.LiveCallController, :transfer}, :now},
    {"hang_up_call", :post, "/v1/calls/:id/hangup", {Api.LiveCallController, :hangup}, :now},
    {"create_dial_rule", :post, "/v1/dial-rules", {Api.DialRuleController, :create}, :approval},
    {"update_dial_rule", :patch, "/v1/dial-rules/:id", {Api.DialRuleController, :update},
     :approval},
    {"delete_dial_rule", :delete, "/v1/dial-rules/:id", {Api.DialRuleController, :delete},
     :approval},
    {"create_dial_group", :post, "/v1/dial-groups", {Api.DialRuleController, :create_group},
     :approval},
    {"update_dial_group", :patch, "/v1/dial-groups/:id", {Api.DialRuleController, :update_group},
     :approval},
    {"create_incoming_rule", :post, "/v1/incoming-rules", {Api.IncomingRuleController, :create},
     :approval},
    {"update_incoming_rule", :patch, "/v1/incoming-rules/:id",
     {Api.IncomingRuleController, :update}, :approval},
    {"delete_incoming_rule", :delete, "/v1/incoming-rules/:id",
     {Api.IncomingRuleController, :delete}, :approval},
    {"set_recording_rule", :put, "/v1/recording-rules", {Api.RecordingController, :set_rule},
     :approval}
  ]

  @wait " This change waits for a company admin's approval: the reply says so and gives a change id for check_change."

  @doc "The write tools for `tools/list`: those the key's scopes allow (none for a read-only key)."
  def list(key) do
    tools =
      for {name, method, path, {mod, action}, kind} <- @tools,
          op = mod.operation(action),
          ApiKey.allows?(key, op.scope) do
        %{
          name: name,
          description: op.summary <> "." <> if(kind == :approval, do: @wait, else: ""),
          inputSchema: schema(method, path, op),
          annotations: %{
            readOnlyHint: false,
            destructiveHint: method == :delete,
            openWorldHint: name in ~w(place_call transfer_call)
          }
        }
      end

    if tools == [], do: [], else: tools ++ [check_tool()]
  end

  defp check_tool do
    %{
      name: "check_change",
      description:
        "Whether a change that waited for approval was approved (and applied, with the API's reply), rejected, or is still waiting.",
      inputSchema: %{
        type: "object",
        properties: %{id: %{type: "string", description: "the change id the tool gave"}},
        required: ["id"]
      },
      annotations: %{readOnlyHint: true, openWorldHint: false}
    }
  end

  defp schema(method, path, op) do
    ids = Request.path_params(path)
    body = Map.get(op, :body) || %{}
    props = Map.get(body, :properties, %{})
    # A PATCH changes only what it is given.
    required = if method == :patch, do: [], else: Map.get(body, :required, [])

    %{
      type: "object",
      properties:
        props
        |> Map.merge(Map.new(ids, &{&1, %{type: "string"}}))
        |> Map.put(:reason, %{
          type: "string",
          description: "why, in a sentence: shown to the people who check or approve it"
        }),
      required: ids ++ Enum.map(required, &to_string/1)
    }
  end

  @doc """
  Runs a write tool for the MCP request `conn`: `{:ok, data}`, `{:error, message}` or `:unknown`.
  A change that waits returns `{:ok, %{"status" => "waiting_for_approval", ...}}`.
  """
  def call(conn, "check_change", args) do
    with :ok <- allowed(conn.assigns.api_key, "write") do
      case Core.get_agent_change(conn.assigns.current_scope, args["id"]) do
        nil -> {:error, "no such change"}
        c -> {:ok, view(c)}
      end
    end
  end

  def call(conn, name, args) do
    with {_, method, path, {mod, action}, kind} <- List.keyfind(@tools, name, 0) || :unknown,
         op = mod.operation(action),
         :ok <- allowed(conn.assigns.api_key, op.scope),
         {:ok, filled} <- Request.fill(path, args),
         body = body(method, args, path),
         :ok <- known_fields(body, op) do
      if kind == :approval or Core.agent_changes_approval?(conn.assigns.current_scope),
        do: propose(conn, name, method, filled, body, args["reason"]),
        else: now(conn, name, method, filled, body)
    end
  end

  defp allowed(key, scope),
    do: if(ApiKey.allows?(key, scope), do: :ok, else: {:error, "this key may not (#{scope})"})

  # Only the operation's own fields: an unknown one would be shown to the admin but never used,
  # room to push what does run out of sight.
  defp known_fields(body, op) do
    known =
      (Map.get(op, :body) || %{})
      |> Map.get(:properties, %{})
      |> Map.keys()
      |> Enum.map(&to_string/1)

    case Map.keys(body) -- known do
      [] -> :ok
      extra -> {:error, "unknown fields: " <> Enum.join(Enum.sort(extra), ", ")}
    end
  end

  defp body(:delete, _, _), do: %{}

  defp body(_, args, path),
    do: Map.drop(args, ["reason" | Request.path_params(path)])

  defp now(conn, name, method, path, body) do
    case Request.run(conn, conn.assigns.api_key, "MCP: " <> name, method, path, %{}, body) do
      {:ok, json} -> {:ok, json}
      {:error, message, _} -> {:error, message}
    end
  end

  defp propose(conn, name, method, path, body, reason) do
    # Secrets never shown (the summary reaches the audit log, webhooks and the stream); the
    # reason on one line of its own, short, so it cannot pass for part of the change.
    summary =
      "#{name}: #{method |> to_string() |> String.upcase()} #{path} #{Jason.encode!(redact(body))}" <>
        if(is_binary(reason) and reason != "",
          do: "\nReason: " <> (reason |> String.replace(~r/\s+/, " ") |> String.slice(0, 300)),
          else: ""
        )

    attrs = %{tool: name, method: to_string(method), path: path, body: body, summary: summary}

    case Core.propose_agent_change(conn.assigns.current_scope, conn.assigns.api_key, attrs) do
      {:ok, c} ->
        {:ok,
         Map.merge(view(c), %{
           "message" =>
             "Not applied yet: a company admin must approve it in the portal (Agent changes). Check later with check_change.",
           "approve_at" => QPBX.Web.Endpoint.url() <> "/app/agent-changes"
         })}

      {:error, :too_large} ->
        {:error, "the change is too large"}

      {:error, _} ->
        {:error, "the change could not be stored"}
    end
  end

  @secret ~w(pin password secret)
  defp redact(%{} = m),
    do:
      Map.new(m, fn {k, v} ->
        {k, if(to_string(k) in @secret, do: "(hidden)", else: redact(v))}
      end)

  defp redact(l) when is_list(l), do: Enum.map(l, &redact/1)
  defp redact(v), do: v

  defp view(c) do
    %{
      "change_id" => c.id,
      "status" =>
        case Core.AgentChange.state(c) do
          "pending" -> "waiting_for_approval"
          s -> s
        end,
      "tool" => c.tool,
      "summary" => c.summary,
      "decided_by" => c.decided_by_name,
      "result" => c.result
    }
  end

  @doc """
  Runs an approved change (`Core.approve_agent_change/4`'s function): the stored request with
  its key, if the key still works; `from` is the approving admin's connection details.
  """
  def apply_change(change, from, admin_name) do
    case Core.api_key_by_id(change.api_key_id, change.tenant_id) do
      {:ok, key} -> run_as(key, change, from, "MCP: #{change.tool}, approved by #{admin_name}")
      _ -> {:error, %{"message" => "the agent's key is revoked or expired"}}
    end
  end

  defp run_as(key, change, from, via) do
    method = String.to_existing_atom(change.method)

    case Request.run(from, key, via, method, change.path, %{}, change.body) do
      {:ok, json} -> {:ok, json}
      {:error, message, json} -> {:error, Map.put(json, "message", message)}
    end
  end
end
