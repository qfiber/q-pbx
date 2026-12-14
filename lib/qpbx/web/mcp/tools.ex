defmodule QPBX.Web.Mcp.Tools do
  @moduledoc """
  The MCP server's tools (`QPBX.Web.McpController`): read-only, each one `GET` request to the
  `/v1` API run inside the app with the caller's key, so the scope checks, row-level security,
  rate limit and output are the API's. A tool's input schema comes from its endpoint's
  `operation/1` (the OpenAPI description), plus its path parameters.
  """
  alias Plug.Conn
  alias QPBX.Core.ApiKey
  alias QPBX.Web.{Api, Endpoint, Router}

  @max 50

  # name, endpoint path (":id" a required input), controller and action, the description for
  # agents, and fixed query parameters.
  @tools [
    {"find_calls", "/v1/calls", {Api.CallController, :index},
     "Call records of the company, newest first: one row per call (who called whom, when, how long, how it ended). Filter by day, part of a number, extension, direction, disposition, or problems=1 for calls that went wrong. A row's call_uuid is what diagnose_call takes.",
     %{}},
    {"diagnose_call", "/v1/calls/:id/trace", {Api.CallController, :trace},
     "Why a call went the way it did: its hints in plain words (one-way or no audio, behind NAT, the answer never confirmed, refused by a phone or carrier and why, never answered), the path it took (numbers, menus and keys pressed, ring groups, transfers, voicemail), its legs with audio quality, and the SIP ladder. id: the call_uuid from find_calls or live_calls.",
     %{"format" => "json"}},
    {"live_calls", "/v1/calls/live", {Api.LiveCallController, :index},
     "The company's calls in progress now: who, since when, ringing or talking.", %{}},
    {"find_extensions", "/v1/extensions", {Api.ExtensionController, :index},
     "The company's extensions (number, name, settings). A row's id is what extension_status takes.",
     %{}},
    {"extension_status", "/v1/extensions/:id/registrations",
     {Api.ExtensionController, :registrations},
     "An extension's phones and apps: which are registered now, from where, and for each recent registration attempt its result in plain words (registered, wrong password, unknown device, refused, rate limited) and whether the registration ran out. id: from find_extensions.",
     %{}},
    {"numbers", "/v1/numbers", {Api.NumberController, :index},
     "The company's phone numbers and where each one's calls go.", %{}},
    {"recordings", "/v1/recordings", {Api.RecordingController, :index},
     "Call recordings: who, when, how long, which call (no audio here).", %{}},
    {"voicemails", "/v1/voicemails", {Api.VoicemailController, :index},
     "Voicemail messages: for which extension, from whom, when, how long, heard or not (no audio here).",
     %{}},
    {"call_report", "/v1/calls/report", {Api.CallController, :report},
     "Calls with the outside over a range of days: totals answered and missed, by day, by hour of the day, by number, extension and ring group.",
     %{}},
    {"alerts", "/v1/alerts", {Api.AlertController, :index},
     "The company's alerts: what went wrong lately (security, trunks, usage, emergency calls), open or resolved.",
     %{}},
    {"audit_log", "/v1/audit", {Api.AuditController, :index},
     "Who changed what in the company, newest first.", %{}}
  ]

  @routing %{
    "ivr" => "ivrs",
    "time_condition" => "time-conditions",
    "queue" => "queues",
    "ring_group" => "ring-groups",
    "incoming_rule" => "incoming-rules"
  }

  @doc "The tools for `tools/list`: those the key's scopes allow."
  def list(key) do
    for(
      {name, path, {mod, action}, description, fixed} <- @tools,
      op = mod.operation(action),
      ApiKey.allows?(key, op.scope)
    ) do
      %{
        name: name,
        description: description,
        inputSchema: schema(path, op, fixed),
        annotations: %{readOnlyHint: true, openWorldHint: false}
      }
    end ++ [routing_tool()]
  end

  defp routing_tool do
    %{
      name: "routing",
      description:
        "The company's call routing objects: kind ivr (menus and their keys), time_condition (open hours and holidays), queue, ring_group or incoming_rule. Without id, the list of that kind; with id, one of them in full.",
      inputSchema: %{
        type: "object",
        properties: %{
          kind: %{type: "string", enum: Map.keys(@routing)},
          id: %{type: "string", description: "one object's id, from the list"}
        },
        required: ["kind"]
      },
      annotations: %{readOnlyHint: true, openWorldHint: false}
    }
  end

  defp schema(path, op, fixed) do
    ids = path_params(path)

    query =
      for p <- Map.get(op, :params, []),
          p.in == "query",
          not Map.has_key?(fixed, p.name),
          into: %{} do
        {p.name, query_schema(p)}
      end

    %{
      type: "object",
      properties: Map.merge(query, Map.new(ids, &{&1, %{type: "string"}})),
      required: ids
    }
  end

  defp query_schema(%{name: "limit"}),
    do: %{type: "integer", minimum: 1, maximum: @max, description: "rows (at most #{@max})"}

  defp query_schema(%{schema: schema} = p) do
    case p[:description] do
      d when is_binary(d) and d != "" -> Map.put(schema, :description, d)
      _ -> schema
    end
  end

  defp path_params(path),
    do: ~r/:(\w+)/ |> Regex.scan(path, capture: :all_but_first) |> List.flatten()

  @doc """
  Runs a tool: `{:ok, data}` (the API's JSON), `{:error, message}` (the API refused, shown to
  the agent), or `:unknown`.
  """
  def call(conn, "routing", args) do
    case @routing[args["kind"]] do
      nil -> {:error, "kind must be one of #{Enum.join(Map.keys(@routing), ", ")}"}
      seg -> get(conn, routing_path(seg, args["id"]), %{"limit" => "#{@max}"})
    end
  end

  def call(conn, name, args) do
    case List.keyfind(@tools, name, 0) do
      {_, path, {mod, action}, _, fixed} ->
        run(conn, name, path, mod.operation(action), fixed, args)

      nil ->
        :unknown
    end
  end

  defp run(conn, name, path, op, fixed, args) do
    with {:ok, path} <- fill(path, args) do
      known = op |> Map.get(:params, []) |> Enum.map(& &1.name)

      query =
        args
        |> Map.take(known)
        |> Map.new(fn {k, v} -> {k, to_string(v)} end)
        |> limited()
        |> Map.merge(fixed)

      conn |> get(path, query) |> trimmed(name)
    end
  end

  defp routing_path(seg, id) when is_binary(id) and id != "",
    do: "/v1/#{seg}/#{URI.encode(id, &URI.char_unreserved?/1)}"

  defp routing_path(seg, _), do: "/v1/#{seg}"

  defp fill(path, args) do
    Enum.reduce_while(path_params(path), {:ok, path}, fn name, {:ok, p} ->
      case args[name] do
        v when is_binary(v) and v != "" ->
          {:cont, {:ok, String.replace(p, ":" <> name, URI.encode(v, &URI.char_unreserved?/1))}}

        _ ->
          {:halt, {:error, "#{name} is required"}}
      end
    end)
  end

  defp limited(%{"limit" => l} = q) do
    case Integer.parse(l) do
      {n, ""} when n in 1..@max -> q
      _ -> Map.put(q, "limit", "#{@max}")
    end
  end

  defp limited(q), do: Map.put(q, "limit", "20")

  # A call's SIP messages without their full text: the ladder is enough for an agent.
  defp trimmed({:ok, %{"data" => %{"messages" => m} = d} = body}, "diagnose_call"),
    do: {:ok, %{body | "data" => %{d | "messages" => Enum.map(m, &Map.delete(&1, "text"))}}}

  # Call rows without their raw media counters (diagnose_call explains the audio).
  defp trimmed({:ok, %{"data" => rows} = body}, "find_calls") when is_list(rows),
    do: {:ok, %{body | "data" => Enum.map(rows, &Map.delete(&1, "facts"))}}

  defp trimmed(result, _), do: result

  # The `/v1` request inside the app, with the caller's key, address and host.
  defp get(conn, path, query) do
    url = path <> "?" <> URI.encode_query(query)

    resp =
      Plug.Adapters.Test.Conn.conn(%Conn{}, :get, url, nil)
      |> Map.merge(%{
        remote_ip: conn.remote_ip,
        host: conn.host,
        scheme: conn.scheme,
        port: conn.port
      })
      |> Conn.put_req_header(
        "authorization",
        conn |> Conn.get_req_header("authorization") |> hd()
      )
      |> Conn.put_req_header("accept", "application/json")
      |> Conn.put_private(:phoenix_endpoint, Endpoint)
      |> Conn.fetch_query_params()
      |> then(&%{&1 | body_params: %{}, params: &1.query_params})
      |> Router.call(Router.init([]))

    case {resp.status, Jason.decode(resp.resp_body || "")} do
      {200, {:ok, body}} -> {:ok, body}
      {_, {:ok, %{"error" => %{"message" => m}}}} -> {:error, m}
      {status, _} -> {:error, "the request failed (HTTP #{status})"}
    end
  end
end
