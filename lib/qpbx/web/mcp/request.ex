defmodule QPBX.Web.Mcp.Request do
  @moduledoc """
  A `/v1` request run inside the app for an MCP tool, with a company key already checked
  (passed in the conn's private data, which no client can set: `Api.Auth.key/1` takes it from
  there). The API's scope checks, row-level security, rate limit and output apply; its audit
  entries name the key with `via` ("MCP: set_number_destination").
  """
  alias Plug.Conn
  alias QPBX.Web.{Endpoint, Router}

  @doc """
  `from`: where the request came from (`remote_ip`, `host`, `scheme`, `port`: the MCP request,
  or the admin's approving it). `{:ok, json}` for a 2xx reply (`%{}` when empty), else
  `{:error, message, json}`.
  """
  def run(from, key, via, method, path, query \\ %{}, body \\ %{}) do
    url = if query == %{}, do: path, else: path <> "?" <> URI.encode_query(query)

    resp =
      Plug.Adapters.Test.Conn.conn(%Conn{}, method, url, nil)
      |> Map.merge(Map.take(from, [:remote_ip, :host, :scheme, :port]))
      |> Conn.put_req_header("accept", "application/json")
      |> Conn.put_private(:phoenix_endpoint, Endpoint)
      |> Conn.put_private(:qpbx_mcp, %{key: key, via: via})
      |> Conn.fetch_query_params()
      |> then(&%{&1 | body_params: body, params: Map.merge(&1.query_params, body)})
      |> Router.call(Router.init([]))

    json =
      case Jason.decode(resp.resp_body || "") do
        {:ok, j} when is_map(j) -> j
        _ -> %{}
      end

    case {resp.status, json} do
      {s, j} when s in 200..299 -> {:ok, j}
      {_, %{"error" => %{"message" => m}} = j} -> {:error, m, j}
      {s, j} -> {:error, "the request failed (HTTP #{s})", j}
    end
  end

  @doc ~s{A path's parameters (":id" gives "id").}
  def path_params(path),
    do: ~r/:(\w+)/ |> Regex.scan(path, capture: :all_but_first) |> List.flatten()

  @doc "The path with its parameters from `args` (encoded), or `{:error, \"id is required\"}`."
  def fill(path, args) do
    Enum.reduce_while(path_params(path), {:ok, path}, fn name, {:ok, p} ->
      case args[name] do
        v when is_binary(v) and v != "" ->
          {:cont, {:ok, String.replace(p, ":" <> name, URI.encode(v, &URI.char_unreserved?/1))}}

        _ ->
          {:halt, {:error, "#{name} is required"}}
      end
    end)
  end
end
