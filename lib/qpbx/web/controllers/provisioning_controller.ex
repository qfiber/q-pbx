defmodule QPBX.Web.ProvisioningController do
  @moduledoc """
  `GET /prov/cfg<mac>.xml` (Grandstream) or `GET /prov/<mac>.cfg` (Alcatel): a phone's
  configuration (`QPBX.Provisioning.fetch/1`). The phone's
  password comes as HTTP Basic (over HTTPS); without one, or a wrong one, once its first-fetch
  window is closed: 401 with a challenge, so the phone asks again with it. At most #{30} fetches a
  minute from one address and #{6} for one MAC (429). Any other file name: 404.
  """
  use QPBX.Web, :controller
  alias QPBX.Web.Api.RateLimit

  @per_ip 30
  @per_mac 6

  def show(conn, %{"file" => file}) do
    with {format, mac} <- file_name(file),
         mac = String.downcase(mac),
         ip = conn.remote_ip |> :inet.ntoa() |> to_string(),
         {:ok, _} <- RateLimit.hit({:prov_ip, ip}, @per_ip),
         {:ok, _} <- RateLimit.hit({:prov_mac, mac}, @per_mac) do
      req = %{
        format: format,
        mac: mac,
        password: basic_password(conn),
        ip: ip,
        user_agent: conn |> get_req_header("user-agent") |> List.first(),
        base_url: QPBX.Web.Endpoint.url()
      }

      reply(conn, format, QPBX.Provisioning.fetch(req))
    else
      {:error, retry_after} when is_integer(retry_after) ->
        conn |> put_resp_header("retry-after", "#{retry_after}") |> send_resp(429, "")

      _ ->
        send_resp(conn, 404, "")
    end
  end

  defp file_name(file) do
    case Regex.run(~r/\A(?:cfg([0-9a-fA-F]{12})\.xml|([0-9a-fA-F]{12})\.cfg)\z/, file) do
      [_, mac] -> {:grandstream, mac}
      [_, "", mac] -> {:alcatel, mac}
      nil -> nil
    end
  end

  # sobelow_skip ["XSS.SendResp"]
  # The file is built from the database (QPBX.Provisioning.Grandstream escapes every value,
  # QPBX.Provisioning.Alcatel keeps each on its line); nothing from the request is echoed, and it
  # is served as XML or plain text.
  defp reply(conn, format, {:ok, file}),
    do:
      conn
      |> content_type(format)
      |> put_resp_header("cache-control", "no-store")
      |> send_resp(200, file)

  defp reply(conn, _format, error), do: reply(conn, error)

  defp content_type(conn, :alcatel), do: put_resp_content_type(conn, "text/plain")
  defp content_type(conn, _grandstream), do: put_resp_content_type(conn, "text/xml")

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
