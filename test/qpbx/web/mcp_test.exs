defmodule QPBX.Web.McpTest do
  @moduledoc "The MCP server: keys, the JSON-RPC methods and the read-only tools over /v1."
  use QPBX.Web.ConnCase, async: true
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Telephony.Cdrs

  setup do
    t = tenant_fixture()
    uuid = Ecto.UUID.generate()

    Cdrs.insert_batch(
      [
        Cdrs.from_json(%{
          "variables" => %{
            "uuid" => uuid,
            "call_uuid" => uuid,
            "qpbx_tenant" => t.id,
            "qpbx_caller" => "101",
            "qpbx_destination" => "0521234567",
            "start_epoch" => "#{System.os_time(:second) - 60}",
            "end_epoch" => "#{System.os_time(:second) - 50}",
            "answer_epoch" => "#{System.os_time(:second) - 59}",
            "billsec" => "9",
            "hangup_cause" => "NORMAL_CLEARING",
            "rtp_audio_in_media_packet_count" => "0",
            "rtp_audio_out_media_packet_count" => "480",
            "read_codec" => "PCMA"
          }
        })
      ],
      %{t.id => t.timezone}
    )

    {_, token} = api_key_fixture(Core.scope_for(user_fixture(t)), ["read"])
    %{tenant: t, uuid: uuid, token: token}
  end

  defp rpc(conn, token, method, params \\ %{}, id \\ 1) do
    conn
    |> put_req_header("authorization", "Bearer " <> token)
    |> put_req_header("content-type", "application/json")
    |> post("/mcp", Jason.encode!(%{jsonrpc: "2.0", id: id, method: method, params: params}))
  end

  defp tool(conn, token, name, args) do
    %{"result" => r} =
      conn |> rpc(token, "tools/call", %{name: name, arguments: args}) |> json_response(200)

    text = hd(r["content"])["text"]
    {r["isError"], if(r["isError"], do: text, else: Jason.decode!(text))}
  end

  test "initialize, ping, tools/list: read-only tools with schemas from the API", %{
    conn: conn,
    token: token
  } do
    r =
      conn
      |> rpc(token, "initialize", %{protocolVersion: "2025-06-18", capabilities: %{}})
      |> json_response(200)

    assert r["result"]["protocolVersion"] == "2025-06-18"
    assert r["result"]["capabilities"]["tools"]
    assert r["result"]["instructions"] =~ "diagnose_call"

    r =
      build_conn()
      |> rpc(token, "initialize", %{protocolVersion: "1999-01-01"})
      |> json_response(200)

    assert r["result"]["protocolVersion"] == "2025-11-25"

    assert %{"result" => %{}} = build_conn() |> rpc(token, "ping") |> json_response(200)

    tools = (build_conn() |> rpc(token, "tools/list") |> json_response(200))["result"]["tools"]
    names = Enum.map(tools, & &1["name"])
    assert "diagnose_call" in names and "find_calls" in names and "routing" in names
    assert Enum.all?(tools, & &1["annotations"]["readOnlyHint"])
    # live_calls needs the "calls" scope too, as in the API.
    refute "live_calls" in names

    find = Enum.find(tools, &(&1["name"] == "find_calls"))
    assert find["inputSchema"]["properties"]["problems"]["enum"] == ["1"]
    assert find["inputSchema"]["properties"]["limit"]["maximum"] == 50
    diagnose = Enum.find(tools, &(&1["name"] == "diagnose_call"))
    assert diagnose["inputSchema"]["required"] == ["id"]
    refute diagnose["inputSchema"]["properties"]["format"]

    # A notification: accepted, no reply.
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("content-type", "application/json")
      |> post("/mcp", Jason.encode!(%{jsonrpc: "2.0", method: "notifications/initialized"}))

    assert response(conn, 202) == ""
  end

  test "find a call, then its diagnosis in plain words", %{conn: conn, token: token, uuid: uuid} do
    {false, %{"data" => [call]}} = tool(conn, token, "find_calls", %{"number" => "0521234567"})
    assert call["call_uuid"] == uuid
    refute Map.has_key?(call, "facts")

    {false, %{"data" => d}} = tool(build_conn(), token, "diagnose_call", %{"id" => uuid})
    assert d["call_id"] == uuid
    assert Enum.any?(d["hints"], &(&1["explanation"] != ""))

    {true, text} = tool(build_conn(), token, "diagnose_call", %{"id" => Ecto.UUID.generate()})
    assert text =~ ~r/not found/i
    {true, "id is required"} = tool(build_conn(), token, "diagnose_call", %{})

    {false, %{"data" => _}} = tool(build_conn(), token, "routing", %{"kind" => "ivr"})
    {true, _} = tool(build_conn(), token, "routing", %{"kind" => "trunk"})
  end

  test "another company's key sees none of it", %{uuid: uuid} do
    other = tenant_fixture()
    {_, token} = api_key_fixture(Core.scope_for(user_fixture(other)), ["read"])
    {false, %{"data" => []}} = tool(build_conn(), token, "find_calls", %{})
    {true, text} = tool(build_conn(), token, "diagnose_call", %{"id" => uuid})
    assert text =~ ~r/not found/i
  end

  test "refused: no key, a platform key, a key without read, another site's page", %{
    conn: conn,
    token: token,
    tenant: t
  } do
    assert conn |> post("/mcp", %{}) |> json_response(401)

    {_, platform} = api_key_fixture(Core.scope_for(platform_admin_fixture()), ["read"])
    assert build_conn() |> rpc(platform, "tools/list") |> json_response(403)

    {_, calls_only} = api_key_fixture(Core.scope_for(user_fixture(t)), ["calls"])
    assert build_conn() |> rpc(calls_only, "tools/list") |> json_response(403)

    assert build_conn()
           |> put_req_header("origin", "https://evil.example.com")
           |> rpc(token, "ping")
           |> json_response(403)

    assert build_conn() |> get("/mcp") |> response(405)
  end

  test "malformed messages and unknown methods are JSON-RPC errors", %{conn: conn, token: token} do
    r =
      conn
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("content-type", "application/json")
      |> post("/mcp", Jason.encode!(%{hello: 1}))
      |> json_response(200)

    assert r["error"]["code"] == -32_600

    assert (build_conn() |> rpc(token, "resources/list") |> json_response(200))["error"]["code"] ==
             -32_601

    r = build_conn() |> rpc(token, "tools/call", %{name: "drop_tables"}) |> json_response(200)
    assert r["error"]["code"] == -32_602
  end

  test "every tool without a required id answers from the API", %{token: token} do
    tools = (build_conn() |> rpc(token, "tools/list") |> json_response(200))["result"]["tools"]

    for t <- tools, t["inputSchema"]["required"] == [] do
      assert {false, _} = tool(build_conn(), token, t["name"], %{}), t["name"]
    end

    for kind <- ~w(ivr time_condition queue ring_group incoming_rule) do
      assert {false, _} = tool(build_conn(), token, "routing", %{"kind" => kind}), kind
    end
  end
end
