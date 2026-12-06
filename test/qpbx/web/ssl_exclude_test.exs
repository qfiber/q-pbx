defmodule QPBX.Web.SSLExcludeTest do
  use ExUnit.Case, async: false
  import Plug.Test
  alias QPBX.Web.SSLExclude

  test "localhost stays on HTTP, everything else is redirected" do
    assert SSLExclude.excluded?(conn(:get, "http://localhost/health"))
    refute SSLExclude.excluded?(conn(:get, "http://portal.example.com/login"))
  end

  test "a cell's edge reports on HTTP; nothing else from it, and no one else" do
    old = Application.get_env(:qpbx, QPBX.Edge)
    Application.put_env(:qpbx, QPBX.Edge, Keyword.put(old || [], :cell_ips, ["10.0.0.2"]))
    on_exit(fn -> Application.put_env(:qpbx, QPBX.Edge, old) end)
    from = fn c, ip -> %{c | remote_ip: ip} end
    report = conn(:post, "http://10.0.0.1:4000/internal/kamailio/registration")
    assert SSLExclude.excluded?(from.(report, {10, 0, 0, 2}))
    refute SSLExclude.excluded?(from.(report, {10, 0, 0, 3}))
    refute SSLExclude.excluded?(from.(conn(:get, "http://10.0.0.1:4000/login"), {10, 0, 0, 2}))
  end
end
