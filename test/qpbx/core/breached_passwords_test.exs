defmodule QPBX.Core.BreachedPasswordsTest do
  use QPBX.DataCase, async: false
  alias QPBX.Core.{BreachedPasswords, Credentials}

  @pw "correct horse battery staple"

  setup do
    old = Application.get_env(:qpbx, BreachedPasswords)
    on_exit(fn -> Application.put_env(:qpbx, BreachedPasswords, old) end)

    Application.put_env(:qpbx, BreachedPasswords,
      enabled: true,
      req_options: [plug: {Req.Test, __MODULE__}]
    )

    <<prefix::binary-5, suffix::binary>> = Base.encode16(:crypto.hash(:sha, @pw))
    %{prefix: prefix, suffix: suffix}
  end

  test "only the hash's first 5 characters are sent; a listed suffix is breached, a padding one not",
       %{prefix: prefix, suffix: suffix} do
    Req.Test.stub(__MODULE__, fn conn ->
      assert conn.request_path == "/range/" <> prefix
      assert Plug.Conn.get_req_header(conn, "add-padding") == ["true"]
      Plug.Conn.send_resp(conn, 200, "0000000000000000000000000000000000A:3\r\n#{suffix}:42\r\n")
    end)

    assert BreachedPasswords.breached?(@pw)
    cs = Credentials.password_changeset(%QPBX.Core.User{}, %{password: @pw})
    assert "has appeared in a data breach; choose another" in errors_on(cs).password

    Req.Test.stub(__MODULE__, &Plug.Conn.send_resp(&1, 200, "#{suffix}:0\r\n"))
    refute BreachedPasswords.breached?(@pw)
    assert Credentials.password_changeset(%QPBX.Core.User{}, %{password: @pw}).valid?
  end

  test "the service failing lets the password through; a short one is never looked up" do
    Req.Test.stub(__MODULE__, &Plug.Conn.send_resp(&1, 503, ""))
    assert Credentials.password_changeset(%QPBX.Core.User{}, %{password: @pw}).valid?

    Req.Test.stub(__MODULE__, fn _ -> flunk("looked up") end)
    refute Credentials.password_changeset(%QPBX.Core.User{}, %{password: "short"}).valid?
  end
end
