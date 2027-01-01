defmodule QPBX.Web.DirectoryController do
  @moduledoc """
  What the cells ask of the directory (`QPBX.Directory`): joining with a token, and with their
  certificate a heartbeat, the platform's settings (`QPBX.Directory.Settings`), whose pass someone brings
  (`QPBX.Directory.Passes`), its shares of resellers' calls (`QPBX.Directory.CallShares`), the companies that move (`QPBX.Directory.Moves`) and the changes of their names (`QPBX.Directory.Index`). nginx ends
  TLS, so the client has shown it holds the certificate's key, and gives the certificate in
  `X-Cell-Certificate`, always overwriting the client's.
  `locate/2` is nginx's own question, which cell a client's request is for (`auth_request`, role
  `nginx`). On an installation that is no directory these routes do not exist.
  """
  use QPBX.Web, :controller
  alias QPBX.Directory
  alias QPBX.Provisioning
  alias QPBX.Web.RealIP

  plug QPBX.Web.DirectoryOnly
  plug :authenticate_cell when action not in [:join, :locate]

  def join(conn, params) do
    with {:ok, request} <- Base.decode64(to_string_or_empty(params["request"])),
         {:ok, certificate, authority} <- Directory.accept_cell(params["token"], request) do
      json(conn, %{
        certificate: Base.encode64(certificate),
        authority: Base.encode64(authority)
      })
    else
      {:error, :invalid_token} -> refuse(conn, 401, "invalid_token")
      _ -> refuse(conn, 422, "invalid_request")
    end
  end

  def heartbeat(conn, params) do
    cell = cell(conn)

    # A cell of an older release lists none.
    with {:ok, ended} <- Directory.ended_sessions(cell, params["sessions"] || []),
         {:ok, gone} <- Directory.gone_accounts(cell, params["accounts"] || []),
         {:ok, finished} <- Directory.finished_accounts(cell, params["accounts"] || []),
         {:ok, elsewhere} <- Directory.heartbeat(cell, params) do
      # `alerts`: taken, so the cell leaves telling the directory's people of them to us.
      reply = %{ended: ended, gone: gone, finished: finished, resellers: elsewhere, alerts: true}
      version = Directory.settings_version(cell)
      database = Directory.database_history()

      json(
        conn,
        Map.merge(reply, %{time: DateTime.utc_now(), settings: version, database: database})
      )
    else
      error -> answer(conn, error)
    end
  end

  def pass(conn, params), do: answer(conn, Directory.redeem_pass(cell(conn), params["token"]))

  def shares(conn, params) do
    case Directory.share_calls(cell(conn), params["shares"]) do
      {:ok, shares} -> json(conn, %{shares: shares})
      error -> answer(conn, error)
    end
  end

  def moves(conn, params), do: answer(conn, Directory.moves_of(cell(conn), params["moves"]))

  def switch(conn, %{"move" => "" <> id, "try" => try} = params) when is_integer(try) do
    result =
      case Directory.line(params["problem"]) do
        nil -> Directory.move_over(cell(conn), id, try, List.wrap(params["names"]))
        problem -> Directory.give_up_move(cell(conn), id, try, problem)
      end

    case result do
      :ok -> json(conn, %{done: true})
      {:error, :refused} -> json(conn, %{done: false})
      error -> answer(conn, error)
    end
  end

  def switch(conn, _), do: answer(conn, {:error, :invalid_request})

  def settings(conn, params), do: answer(conn, Directory.settings_part(params["part"]))

  def hand_up(conn, params), do: answer(conn, Directory.take_hand_up(cell(conn), params))

  def reseller(conn, params),
    do: answer(conn, Directory.reseller_part(cell(conn), params["id"], params["part"]))

  # The cell is the certificate's, whatever the body says.
  def reserve(conn, params),
    do: answer(conn, Directory.reserve_names(cell(conn), params["entries"], params["ticket"]))

  def replace(conn, params) do
    last = params["last"] == true
    entries = params["entries"]
    answer(conn, Directory.replace_names(cell(conn), entries, params["ticket"], last))
  end

  def release(conn, params) do
    answer(conn, Directory.release_names(cell(conn), params["entries"], params["ticket"]))
  end

  @doc """
  `GET /internal/directory/cell`: 200, with the cell's host (and port) in `X-QPBX-Cell`; without it the
  directory itself answers the request, as any with an unknown key or phone. The path comes as the
  client sent it (`X-Original-URI`) and is read as the router of a cell will read it.
  """
  def locate(conn, _params) do
    # Not the peer: a request nginx passed on for someone else carries that client's address.
    if RealIP.loopback?(conn.remote_ip) do
      case conn |> header("x-original-uri") |> segments() |> located(conn) do
        %{address: "https://" <> host} -> put_resp_header(conn, "x-qpbx-cell", host)
        nil -> conn
      end
      |> send_resp(200, "")
    else
      send_resp(conn, 403, "")
    end
  end

  defp segments(uri) do
    [path | _] = String.split(uri, "?", parts: 2)
    path |> String.split("/", trim: true) |> Enum.map(&URI.decode/1)
  rescue
    # Not percent-encoding: a cell answers 400.
    ArgumentError -> []
  end

  defp located(["v1", "socket" | _], conn), do: key_cell("api_key", socket_key(conn))

  defp located([top | _], conn) when top in ["v1", "mcp"],
    do: key_cell("api_key", bearer(conn), header(conn, "x-tenant"))

  defp located(["scim", "v2" | _], conn), do: key_cell("scim_token", bearer(conn))

  defp located(["prov", "pb", mac, _file], _conn),
    do: if(mac =~ ~r/\A[0-9a-fA-F]{12}\z/, do: Directory.lookup("mac", mac))

  defp located(["prov", file], conn) do
    case Provisioning.file(file, header(conn, "user-agent")) do
      {:ok, _brand, mac} -> Directory.lookup("mac", mac)
      :error -> nil
    end
  end

  defp located(_, _conn), do: nil

  defp key_cell(kind, key, organization \\ nil),
    do: if(key, do: Directory.key_cell(kind, key, organization))

  # As `QPBX.Web.Api.Auth` and `ScimController` read it.
  defp bearer(conn) do
    case header(conn, "authorization") do
      "Bearer " <> token -> String.trim(token)
      _ -> nil
    end
  end

  # As Phoenix reads it for `QPBX.Web.Api.EventSocket`.
  defp socket_key(conn) do
    listed = conn |> header("sec-websocket-protocol") |> Plug.Conn.Utils.list()

    with [encoded] <- for("base64url.bearer.phx." <> key <- listed, do: key),
         {:ok, key} <- Base.decode64(encoded, padding: false),
         do: key,
         else: (_ -> nil)
  end

  defp header(conn, name), do: conn |> get_req_header(name) |> List.first("")

  defp answer(conn, :ok), do: json(conn, %{})
  defp answer(conn, {:ok, reply}), do: json(conn, reply)
  defp answer(conn, {:error, :unknown_cell}), do: refuse(conn, 401, "unknown_cell")
  defp answer(conn, {:error, :busy}), do: refuse(conn, 429, "busy")
  defp answer(conn, {:error, :too_many_names}), do: refuse(conn, 409, "too_many_names")
  defp answer(conn, {:error, :too_many_taken}), do: refuse(conn, 429, "too_many_taken")
  defp answer(conn, {:error, :invalid_pass}), do: refuse(conn, 422, "invalid_pass")
  defp answer(conn, {:error, :invalid_request}), do: refuse(conn, 422, "invalid_request")

  defp cell(conn), do: conn.assigns.cell

  defp to_string_or_empty(text) when is_binary(text), do: text
  defp to_string_or_empty(_), do: ""

  # The connection's own peer: `remote_ip` is already the client's (`RealIP`).
  defp authenticate_cell(conn, _) do
    with true <- RealIP.loopback?(get_peer_data(conn).address),
         [certificate] <- get_req_header(conn, "x-cell-certificate"),
         {:ok, cell} <- Directory.cell_seen(certificate) do
      assign(conn, :cell, cell)
    else
      _ -> refuse(conn, 401, "unknown_cell")
    end
  end

  defp refuse(conn, status, error),
    do: conn |> put_status(status) |> json(%{error: error}) |> halt()
end
