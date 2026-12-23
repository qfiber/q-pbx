defmodule QPBX.Web.TraceController do
  @moduledoc """
  A call's SIP trace as a download: `?format=text` or `?format=pcap`. Tenant admins get their
  side of Q-PBX, platform admins everything (`QPBX.Telephony.call_trace/2` decides by scope).
  """
  use QPBX.Web, :controller
  alias QPBX.Core.User

  # sobelow_skip ["XSS.ContentType", "XSS.SendResp"]
  # The content type is fixed per format, never from the request; nosniff is set.
  def download(conn, %{"id" => id} = params) do
    with true <- allowed?(conn),
         %{} = trace <- QPBX.Telephony.call_trace(conn.assigns.current_scope, id) do
      {body, type, ext} =
        case params["format"] do
          "pcap" ->
            {QPBX.Telephony.call_trace_pcap(trace), "application/vnd.tcpdump.pcap", "pcap"}

          _ ->
            product = QPBX.Core.brand(conn.assigns.current_account).name
            {QPBX.Telephony.call_trace_text(trace, product), "text/plain", "txt"}
        end

      conn
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header("cache-control", "private, no-store")
      |> put_resp_header(
        "content-disposition",
        ~s(attachment; filename="call-#{trace.call_id}.#{ext}")
      )
      |> put_resp_content_type(type, nil)
      |> send_resp(200, body)
    else
      _ -> conn |> put_status(404) |> text("Not found")
    end
  end

  defp allowed?(conn) do
    case conn.assigns.current_scope do
      %{kind: :platform} -> true
      _ -> User.role(conn.assigns.current_account) == "tenant_admin"
    end
  end
end
