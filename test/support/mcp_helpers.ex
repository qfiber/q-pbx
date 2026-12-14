defmodule QPBX.McpHelpers do
  @moduledoc "MCP requests in tests: a JSON-RPC message to `/mcp`, and one tool call."
  use Boundary, top_level?: true, check: [in: false, out: false]
  import Plug.Conn
  import Phoenix.ConnTest
  @endpoint QPBX.Web.Endpoint

  @doc "Posts a JSON-RPC request with the key."
  def rpc(conn, token, method, params \\ %{}, id \\ 1) do
    conn
    |> put_req_header("authorization", "Bearer " <> token)
    |> put_req_header("content-type", "application/json")
    |> post("/mcp", Jason.encode!(%{jsonrpc: "2.0", id: id, method: method, params: params}))
  end

  @doc "`{is_error, text or decoded JSON}` of a tool call."
  def tool(conn, token, name, args) do
    %{"result" => r} =
      conn |> rpc(token, "tools/call", %{name: name, arguments: args}) |> json_response(200)

    text = hd(r["content"])["text"]
    {r["isError"], if(r["isError"], do: text, else: Jason.decode!(text))}
  end

  @doc "The names `tools/list` gives the key."
  def tool_names(conn, token) do
    %{"result" => %{"tools" => tools}} = conn |> rpc(token, "tools/list") |> json_response(200)
    Enum.map(tools, & &1["name"])
  end
end
