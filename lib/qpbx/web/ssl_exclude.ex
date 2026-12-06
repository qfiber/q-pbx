defmodule QPBX.Web.SSLExclude do
  @moduledoc """
  Requests that stay on plain HTTP: local health checks (nginx answers ACME challenges), and in a
  cell the edges' reports to `/internal/` from the cell's servers (the firewall admits only them).
  """

  def excluded?(%Plug.Conn{host: host}) when host in ["localhost", "127.0.0.1", "::1"], do: true

  def excluded?(%Plug.Conn{request_path: "/internal/" <> _, remote_ip: ip}),
    do: to_string(:inet.ntoa(ip)) in (QPBX.Edge.config()[:cell_ips] || [])

  def excluded?(_), do: false
end
