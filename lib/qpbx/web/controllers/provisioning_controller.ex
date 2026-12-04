defmodule QPBX.Web.ProvisioningController do
  @moduledoc """
  `GET /prov/cfg<mac>.xml`: a phone's configuration (`QPBX.Provisioning.fetch/1`). The phone's
  password comes as HTTP Basic (over HTTPS); without one, or a wrong one, once its first-fetch
  window is closed: 401 with a challenge, so the phone asks again with it. At most #{30} fetches a
  minute from one address and #{6} for one MAC (429). Any other file name: 404.
  """
  use QPBX.Web, :controller
  alias QPBX.Web.Api.RateLimit

  @per_ip 30
  @per_mac 6

  def show(conn, %{"file" => file}) do
    with [_, mac] <- Regex.run(~r/\Acfg([0-9a-fA-F]{12})\.xml\z/, file),
         mac = String.downcase(mac),
         ip = conn.remote_ip |> :inet.ntoa() |> to_string(),
         {:ok, _} <- RateLimit.hit({:prov_ip, ip}, @per_ip),
         {:ok, _} <- RateLimit.hit({:prov_mac, mac}, @per_mac) do
      req = %{
        mac: mac,
        password: basic_password(conn),
        ip: ip,
        user_agent: conn |> get_req_header("user-agent") |> List.first(),
        base_url: QPBX.Web.Endpoint.url()
      }

      reply(conn, QPBX.Provisioning.fetch(req))
    else
      {:error, retry_after} when is_integer(retry_after) ->
        conn |> put_resp_header("retry-after", "#{retry_after}") |> send_resp(429, "")

      _ ->
        send_resp(conn, 404, "")
    end
  end

  # sobelow_skip ["XSS.SendResp"]
  # The XML is built from the database, every value escaped (QPBX.Provisioning.Grandstream);
  # nothing from the request is echoed, and it is served as text/xml.
  defp reply(conn, {:ok, xml}),
    do:
      conn
      |> put_resp_content_type("text/xml")
      |> put_resp_header("cache-control", "no-store")
      |> send_resp(200, xml)

  defp reply(conn, {:error, :unauthorized}),
    do:
      conn
      |> put_resp_header("www-authenticate", ~s(Basic realm="Q-PBX provisioning"))
      |> send_resp(401, "")

  defp reply(conn, {:error, :not_found}), do: send_resp(conn, 404, "")

  # HTTP Basic: the password part (the user name is not checked; the MAC names the device).
  defp basic_password(conn) do
    with ["Basic " <> b64] <- get_req_header(conn, "authorization"),
         {:ok, pair} <- Base.decode64(String.trim(b64)),
         [_user, password] <- String.split(pair, ":", parts: 2) do
      password
    else
      _ -> nil
    end
  end
end
