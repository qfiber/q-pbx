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

  test "files from before S3 are read, moved to it and deleted", %{store: store} do
    root = Path.join(System.tmp_dir!(), "qpbx-s3-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(root) end)
    s3 = Keyword.put(Application.get_env(:qpbx, Storage), :root, root)
    Application.put_env(:qpbx, Storage, Keyword.put(s3, :backend, Storage.Local))
    {:ok, key} = Storage.put("faxes", "old fax")
    {:ok, gone} = Storage.put("faxes", "deleted fax")
    Application.put_env(:qpbx, Storage, s3)

    assert {:ok, "old fax"} = Storage.get(key)
    assert :ok = Storage.delete(gone)
    assert {:error, :enoent} = Storage.get(gone)

    assert Storage.move_to_s3() == %{moved: 1, failed: 0}
    refute File.exists?(Path.join(root, key))
    assert Agent.get(store, & &1.objects["/files/cell-1/" <> key])
    assert {:ok, "old fax"} = Storage.get(key)
    assert Storage.move_to_s3() == %{moved: 0, failed: 0}
  end

  test "a file moved by two at once is kept", %{store: store} do
    root = Path.join(System.tmp_dir!(), "qpbx-s3-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(root) end)
    s3 = Keyword.put(Application.get_env(:qpbx, Storage), :root, root)
    Application.put_env(:qpbx, Storage, Keyword.put(s3, :backend, Storage.Local))
    keys = for n <- 1..30, do: elem(Storage.put("faxes", "fax #{n}"), 1)
    Application.put_env(:qpbx, Storage, s3)

    moved = 1..4 |> Enum.map(fn _ -> Task.async(&Storage.move_to_s3/0) end) |> Task.await_many()
    assert Enum.sum_by(moved, & &1.moved) == 30
    assert map_size(Agent.get(store, & &1.objects)) == 30
    for key <- keys, do: assert({:ok, "fax " <> _} = Storage.get(key))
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
