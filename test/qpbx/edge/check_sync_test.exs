defmodule QPBX.Edge.CheckSyncTest do
  use ExUnit.Case, async: false
  alias QPBX.Edge

  setup do
    old = Application.get_env(:qpbx, QPBX.Edge)

    Application.put_env(:qpbx, QPBX.Edge,
      jsonrpc_url: "http://kamailio.test/RPC",
      req_options: [plug: {Req.Test, __MODULE__}]
    )

    on_exit(fn -> Application.put_env(:qpbx, QPBX.Edge, old || []) end)
  end

  # A fake Kamailio: the device's registrations, and the requests it is asked to send.
  defp kamailio(contacts) do
    me = self()

    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      %{"method" => method, "params" => params} = Jason.decode!(body)

      case method do
        "ul.lookup" when contacts == [] ->
          Req.Test.json(conn, %{"jsonrpc" => "2.0", "error" => %{"code" => 404}, "id" => 1})

        "ul.lookup" ->
          Req.Test.json(conn, %{
            "jsonrpc" => "2.0",
            "result" => %{"Contacts" => contacts},
            "id" => 1
          })

        "tm.t_uac_wait" ->
          send(me, {:sent, params})
          Req.Test.json(conn, %{"jsonrpc" => "2.0", "result" => [200, "OK"], "id" => 1})
      end
    end)
  end

  test "a NOTIFY check-sync to each address the device registered from, behind NAT to its source" do
    kamailio([
      %{
        "Contact" => %{
          "Address" => "sips:101-desk@10.0.0.5:5061;transport=tls",
          "Received" => "sip:198.51.100.7:40000;transport=tls",
          "Socket" => "tls:203.0.113.1:5061"
        }
      },
      %{
        "Contact" => %{
          "Address" => "sip:101-desk@198.51.100.8:5060",
          "Received" => "[not set]",
          "Socket" => "udp:203.0.113.1:5060"
        }
      }
    ])

    assert {:ok, [200, 200]} = Edge.check_sync("101-desk", "acme.pbx.test")

    assert_received {:sent,
                     [
                       "NOTIFY",
                       "sips:101-desk@10.0.0.5:5061;transport=tls",
                       "sip:198.51.100.7:40000;transport=tls",
                       "tls:203.0.113.1:5061",
                       headers,
                       ""
                     ]}

    assert headers =~ "Event: check-sync\r\n" and headers =~ "To: <sip:101-desk@acme.pbx.test>"

    assert_received {:sent,
                     [
                       "NOTIFY",
                       "sip:101-desk@198.51.100.8:5060",
                       ".",
                       "udp:203.0.113.1:5060",
                       _,
                       ""
                     ]}
  end

  test "a device that is not registered" do
    kamailio([])
    assert {:error, :not_registered} = Edge.check_sync("101-desk", "acme.pbx.test")
  end
end
