defmodule QPBX.Web.ProvisioningController do
  @moduledoc """
  `GET /prov/<file>`: a phone's configuration (`QPBX.Provisioning.fetch/1`), the brand and MAC
  told by `QPBX.Provisioning.file/2` (`cfg<mac>.xml` Grandstream, `<mac>.cfg` Alcatel). The phone's
  password comes as HTTP Basic (over HTTPS); without one, or a wrong one, once its first-fetch
  window is closed: 401 with a challenge, so the phone asks again with it. At most #{30} fetches a
  minute from one address and #{6} for one MAC (429). Any other file name: 404. The company
  phonebook (`phonebook/2`) the same way, always with the password.
  """
  use QPBX.Web, :controller
  alias QPBX.Web.Api.RateLimit

  @per_ip 30
  @per_mac 6

  @doc """
  `GET /prov/pb/<mac>/<file>`: the company phonebook (#50) in the format the file names
  (`QPBX.Provisioning.phonebook/1`: `phonebook.xml` Grandstream's, `yealink.xml` Yealink's).
  """
  def phonebook(conn, %{"mac" => mac, "file" => file}) do
    if Regex.match?(~r/\A[0-9a-fA-F]{12}\z/, mac),
      do:
        limited(conn, mac, fn mac, _ip ->
          reply(
            conn,
            :grandstream,
            QPBX.Provisioning.phonebook(%{mac: mac, file: file, password: basic_password(conn)})
          )
        end),
      else: send_resp(conn, 404, "")
  end

  def show(conn, %{"file" => file}) do
    user_agent = conn |> get_req_header("user-agent") |> List.first()

    case QPBX.Provisioning.file(file, user_agent) do
      {:ok, format, mac} ->
        limited(conn, mac, fn mac, ip ->
          req = %{
            format: format,
            file: file,
            mac: mac,
            password: basic_password(conn),
            ip: ip,
            user_agent: user_agent,
            base_url: QPBX.Web.Endpoint.url()
          }

          reply(conn, format, QPBX.Provisioning.fetch(req))
        end)

      :error ->
        send_resp(conn, 404, "")
    end
  end

  # The rate limits per address and per MAC, then `fun` with the MAC (lower case) and address.
  defp limited(conn, mac, fun) do
    mac = String.downcase(mac)
    ip = conn.remote_ip |> :inet.ntoa() |> to_string()

    with {:ok, _} <- RateLimit.hit({:prov_ip, ip}, @per_ip),
         {:ok, _} <- RateLimit.hit({:prov_mac, mac}, @per_mac) do
      fun.(mac, ip)
    else
      {:error, retry_after} ->
        conn |> put_resp_header("retry-after", "#{retry_after}") |> send_resp(429, "")
    end
  end

  # sobelow_skip ["XSS.SendResp"]
  # The file is built from the database (each brand module escapes its values or keeps each on
  # its line); nothing from the request is echoed, and it is served as XML or plain text.
  defp reply(conn, format, {:ok, file}),
    do:
      conn
      |> content_type(format)
      |> put_resp_header("cache-control", "no-store")
      |> send_resp(200, file)

  defp reply(conn, _format, error), do: reply(conn, error)

  # sobelow_skip ["XSS.ContentType"]
  # A fixed value per brand module (`QPBX.Provisioning.Brand`), never from the request.
  defp content_type(conn, format),
    do: put_resp_content_type(conn, QPBX.Provisioning.content_type(format))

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
