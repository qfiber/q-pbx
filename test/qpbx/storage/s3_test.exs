defmodule QPBX.Storage.S3Test do
  use ExUnit.Case, async: false
  alias QPBX.Storage

  # A store in an Agent, answering as S3 does; it keeps the paths and signatures it saw.
  setup do
    {:ok, store} = Agent.start_link(fn -> %{objects: %{}, seen: []} end)
    old = Application.get_env(:qpbx, Storage)

    plug = fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      auth = Plug.Conn.get_req_header(conn, "authorization")

      Agent.update(
        store,
        &%{&1 | seen: [{conn.method, conn.host, conn.request_path, auth} | &1.seen]}
      )

      objects = Agent.get(store, & &1.objects)

      case {conn.method, objects[conn.request_path]} do
        {"PUT", _} ->
          Agent.update(store, &put_in(&1.objects[conn.request_path], body))
          Plug.Conn.send_resp(conn, 200, "")

        {"GET", nil} ->
          Plug.Conn.send_resp(conn, 404, "")

        {"GET", data} ->
          Plug.Conn.send_resp(conn, 200, data)

        {"DELETE", _} ->
          Agent.update(store, &%{&1 | objects: Map.delete(&1.objects, conn.request_path)})
          Plug.Conn.send_resp(conn, 204, "")
      end
    end

    Application.put_env(
      :qpbx,
      Storage,
      Keyword.merge(old,
        backend: Storage.S3,
        s3: [
          endpoint: "s3.example.test",
          bucket: "files",
          prefix: "cell-1",
          uri_style: "path",
          access_key: "AKID",
          secret_key: "secret",
          region: "eu-1",
          req_options: [plug: plug, retry: false]
        ]
      )
    )

    on_exit(fn -> Application.put_env(:qpbx, Storage, old) end)
    %{store: store}
  end

  test "files go to the bucket under the prefix, signed, encrypted; read back and deleted",
       %{store: store} do
    {:ok, key} = Storage.put("voicemail", "hello voicemail")
    assert {:ok, "hello voicemail"} = Storage.get(key)

    path = "/files/cell-1/" <> key
    stored = Agent.get(store, & &1.objects[path])
    refute stored =~ "hello voicemail"

    [{"GET", "s3.example.test", ^path, [auth]} | _] = Agent.get(store, & &1.seen)
    assert auth =~ "AWS4-HMAC-SHA256 Credential=AKID/" and auth =~ "/eu-1/s3/aws4_request"

    assert :ok = Storage.delete(key)
    assert {:error, :enoent} = Storage.get(key)
    # Deleting what is gone is fine (a retried clean-up).
    assert :ok = Storage.delete(key)
  end

  test "host style puts the bucket in the host name", %{store: store} do
    cfg = Application.get_env(:qpbx, Storage)
    Application.put_env(:qpbx, Storage, put_in(cfg, [:s3, :uri_style], "host"))
    {:ok, key} = Storage.put("faxes", "x")
    assert {:ok, "x"} = Storage.get(key)
    path = "/cell-1/" <> key
    assert [{"GET", "files.s3.example.test", ^path, _} | _] = Agent.get(store, & &1.seen)
  end
end
