defmodule QPBX.Directory.ClientTest do
  @moduledoc "A name with two addresses, as a directory with a standby has: the other is asked when one does not answer."
  use ExUnit.Case, async: false
  alias QPBX.Directory.Client
  alias QPBX.DirectoryNginx

  defmodule Json do
    @moduledoc false
    @behaviour Plug
    import Plug.Conn

    @impl true
    def init(opts), do: opts

    @impl true
    def call(conn, {fun}) do
      {status, reply} = fun.(conn)
      conn |> put_resp_content_type("application/json") |> send_resp(status, Jason.encode!(reply))
    end
  end

  @name "receiver.example.test"
  @up {127, 0, 0, 1}
  @other {127, 0, 0, 2}
  @quick [connect_timeout: 2_000, receive_timeout: 3_000, request_timeout: 4_000]

  setup do
    config = Application.get_env(:qpbx, QPBX.Directory)
    lookup = :inet_db.res_option(:lookup)
    :inet_db.set_lookup([:file | lookup])
    for ip <- [@up, @other], do: :inet_db.add_host(ip, [~c"#{@name}", ~c"wrong.example.test"])

    on_exit(fn ->
      Application.put_env(:qpbx, QPBX.Directory, config)
      :inet_db.set_lookup(lookup)
      for ip <- [@up, @other], do: :inet_db.del_host(ip)
      :persistent_term.erase({Client, @name})
    end)
  end

  # The one asked first.
  defp last(ip), do: :persistent_term.put({Client, @name}, ip)

  defp serve(fun, opts \\ []) do
    %{port: port} = {Json, {fun}} |> DirectoryNginx.start(opts) |> URI.parse()
    port
  end

  defp post(port, opts \\ @quick, name \\ @name),
    do: Client.post("https://#{name}:#{port}", "/x", %{}, [], opts)

  test "one that takes the connection and says nothing: the other within seconds, and first from then on" do
    port = serve(fn conn -> {200, %{host: conn.host}} end)
    {:ok, silent} = :gen_tcp.listen(port, ip: @other, active: false)
    last(@other)

    {time, answer} = :timer.tc(fn -> post(port) end)
    # By its name, not its address.
    assert {:ok, %{"host" => @name}} = answer
    assert time in 1_900_000..3_500_000
    assert {:ok, _} = :gen_tcp.accept(silent, 0)

    assert {:ok, _} = post(port)
    assert {:error, :timeout} = :gen_tcp.accept(silent, 0)
  end

  test "one that refuses the connection" do
    port = serve(fn _ -> {200, %{}} end)
    last(@other)
    assert {:ok, %{}} = post(port)
  end

  test "one whose app is away; any other answer is the answer" do
    asked = self()

    port =
      serve(
        fn conn ->
          %{address: ip} = Plug.Conn.get_sock_data(conn)
          send(asked, {:asked, ip})
          {if(ip == @other, do: 502, else: 401), %{}}
        end,
        ip: {0, 0, 0, 0}
      )

    last(@other)
    assert {:error, {401, nil}} = post(port)
    assert_received {:asked, @other}
    assert_received {:asked, @up}

    assert {:error, {401, nil}} = post(port)
    assert_received {:asked, @up}
    refute_received {:asked, _}
  end

  test "two addresses of a name at most" do
    third = {127, 0, 0, 3}
    :inet_db.add_host(third, [~c"#{@name}"])
    on_exit(fn -> :inet_db.del_host(third) end)

    {:ok, ips} = :inet.getaddrs(~c"#{@name}", :inet)
    [_, left_out] = ips -- [@up]
    port = serve(fn _ -> {200, %{}} end, ip: left_out)
    last(@up)
    assert {:error, _} = post(port)
    last(left_out)
    assert {:ok, %{}} = post(port)
  end

  test "the certificate is checked by the name at every address" do
    port = serve(fn _ -> {200, %{}} end, ip: {0, 0, 0, 0})
    assert {:error, text} = post(port, @quick, "wrong.example.test")
    assert text =~ "hostname_check_failed"
  end

  test "a name that leads nowhere" do
    assert {:error, text} = post(1, @quick, "nowhere.invalid")
    assert text =~ "non-existing domain"
  end

  test "one that answers slowly has all of the time when it is not to be shared" do
    port =
      serve(fn _ ->
        Process.sleep(2_400)
        {200, %{slow: true}}
      end)

    last(@up)
    assert {:error, _} = post(port)
    last(@up)
    assert {:ok, %{"slow" => true}} = post(port, [share: false] ++ @quick)
  end
end
