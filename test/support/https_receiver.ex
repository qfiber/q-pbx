defmodule QPBX.HttpsReceiver do
  @moduledoc """
  An HTTPS server on 127.0.0.1 for a test, with its own certificate authority, trusted by
  `QPBX.Integrations.OutboundHTTP` (its address allowed and its CA added, as the lab does) until
  the test ends. `start/1` takes a plug (a module, `{module, opts}`, or a function of the conn
  and its body answering `{status, body}`), and TLS options over its own (and `ip`, to listen
  elsewhere), and returns the server's base URL. Its certificate is also for
  `receiver.example.test`.
  """
  use Boundary, top_level?: true, check: [in: false, out: false]
  import ExUnit.Callbacks

  defmodule FunPlug do
    @moduledoc false
    @behaviour Plug
    # Wrapped: Plug's options may not be a bare function.
    def init({fun}), do: {fun}

    def call(conn, {fun}) do
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      conn = Plug.Conn.fetch_query_params(conn)
      {status, reply} = fun.(conn, body)
      Plug.Conn.send_resp(conn, status, reply)
    end
  end

  def start(plug, tls \\ [])
  def start(fun, tls) when is_function(fun, 2), do: start({FunPlug, {fun}}, tls)

  def start(plug, tls) do
    {ip, tls} = Keyword.pop(tls, :ip, {127, 0, 0, 1})
    k = [key: {:namedCurve, :secp256r1}, digest: :sha256]

    san =
      {:Extension, {2, 5, 29, 17}, false,
       [iPAddress: <<127, 0, 0, 1>>, dNSName: ~c"receiver.example.test"]}

    data =
      :public_key.pkix_test_data(%{
        server_chain: %{root: k, intermediates: [], peer: k ++ [extensions: [san]]},
        client_chain: %{root: k, intermediates: [], peer: k}
      })

    pid =
      start_supervised!(
        {Bandit,
         plug: plug,
         scheme: :https,
         ip: ip,
         port: 0,
         startup_log: false,
         thousand_island_options: [transport_options: Keyword.merge(data.server_config, tls)]}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)
    ca = Path.join(System.tmp_dir!(), "qpbx-test-ca-#{System.unique_integer([:positive])}.pem")

    File.write!(
      ca,
      :public_key.pem_encode(
        for der <- data.client_config[:cacerts], do: {:Certificate, der, :not_encrypted}
      )
    )

    old = Application.get_env(:qpbx, QPBX.Integrations)

    Application.put_env(
      :qpbx,
      QPBX.Integrations,
      Keyword.merge(old || [], allow_cidrs: ["127.0.0.1"], ca_file: ca)
    )

    on_exit(fn ->
      Application.put_env(:qpbx, QPBX.Integrations, old || [])
      File.rm(ca)
    end)

    "https://127.0.0.1:#{port}"
  end
end
