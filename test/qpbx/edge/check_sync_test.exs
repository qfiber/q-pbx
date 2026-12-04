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
  defp kamailio(contacts, reply \\ fn _ -> [200, "OK"] end) do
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
          Req.Test.json(conn, %{"jsonrpc" => "2.0", "result" => reply.(params), "id" => 1})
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

  test "a phone that challenges the NOTIFY gets it again with the digest answer from its password" do
    md5 = &(:crypto.hash(:md5, &1) |> Base.encode16(case: :lower))
    uri = "sip:101-desk@198.51.100.8:5060"

    # As a Grandstream: 401 with its own realm, then 200 only for the right answer.
    kamailio(
      [%{"Contact" => %{"Address" => uri, "Received" => "[not set]", "Socket" => "udp:x"}}],
      fn [_, _, _, _, headers, _] ->
        case Regex.run(~r/Authorization: Digest (.*)\r\n/, headers) do
          nil ->
            [
              401,
              "Unauthorized",
              "CSeq: 1 NOTIFY\r\nWWW-Authenticate: Digest realm=\"gs\", nonce=\"n1\", qop=\"auth\", opaque=\"o1\"\r\n\r\n"
            ]

          [_, a] ->
            f = Map.new(Regex.scan(~r/(\w+)="?([^",]+)"?/, a), fn [_, k, v] -> {k, v} end)
            ha1 = md5.("101-desk:gs:pw")
            good = md5.("#{ha1}:n1:#{f["nc"]}:#{f["cnonce"]}:auth:" <> md5.("NOTIFY:#{uri}"))

            if f["response"] == good and f["uri"] == uri and f["opaque"] == "o1",
              do: [200, "OK"],
              else: [403, "Forbidden"]
        end
      end
    )

    assert {:ok, [200]} = Edge.check_sync("101-desk", "acme.pbx.test", "pw")
    assert_received {:sent, [_, _, _, _, first, _]}
    assert_received {:sent, [_, _, _, _, second, _]}
    # The same call, the next CSeq.
    [call_id] = Regex.run(~r/Call-ID: [^\r]+/, first)
    assert second =~ call_id and first =~ "CSeq: 1 NOTIFY" and second =~ "CSeq: 2 NOTIFY"

    # A wrong password: the phone's refusal; no password: its challenge, not sent again.
    assert {:ok, [403]} = Edge.check_sync("101-desk", "acme.pbx.test", "wrong")
    assert {:ok, [401]} = Edge.check_sync("101-desk", "acme.pbx.test")
  end
end
