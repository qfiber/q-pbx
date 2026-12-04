defmodule QPBX.Web.SecurityHeadersTest do
  use QPBX.Web.ConnCase, async: true

  test "static files, pages and the API carry the security headers once each" do
    for path <- ["/robots.txt", "/login", "/v1/openapi.json"] do
      conn = get(build_conn(), path)

      for {name, value} <- [
            {"x-content-type-options", "nosniff"},
            {"cross-origin-resource-policy", "same-origin"},
            {"cross-origin-opener-policy", "same-origin"}
          ] do
        assert get_resp_header(conn, name) == [value], "#{path} #{name}"
      end

      assert [_] = get_resp_header(conn, "permissions-policy"), path
    end
  end
end
