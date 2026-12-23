defmodule QPBX.Web.CallTraceLiveTest do
  @moduledoc "A call's diagnosis: the ladder and audio for a tenant admin and a platform admin; downloads; the API."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.{Core, Repo}
  alias QPBX.Telephony
  alias QPBX.Telephony.Cdrs
  alias QPBX.Telephony.Trace.{Collector, Hep}

  defp packet(src, dst, first, ms, domain) do
    Hep.encode(%{
      src: src,
      dst: dst,
      at: DateTime.add(~U[2026-11-30 10:00:00.000000Z], ms, :millisecond),
      payload:
        "#{first}\r\nFrom: <sip:101@#{domain}>\r\nTo: <sip:0521234567@#{domain}>\r\nCall-ID: leg-a\r\nCSeq: 1 INVITE\r\n" <>
          "Record-Route: <sip:127.0.0.1;lr>\r\n\r\n"
    })
  end

  setup do
    Application.put_env(:qpbx, QPBX.Telephony.Service, ips: ["203.0.113.5"])
    on_exit(fn -> Application.delete_env(:qpbx, QPBX.Telephony.Service) end)
    pid = start_supervised!({Collector, port: nil})
    Ecto.Adapters.SQL.Sandbox.allow(Repo, self(), pid)

    t = tenant_fixture()
    uuid = Ecto.UUID.generate()

    Cdrs.insert_batch(
      [
        Cdrs.from_json(%{
          "variables" => %{
            "uuid" => uuid,
            "call_uuid" => uuid,
            "qpbx_tenant" => t.id,
            "qpbx_caller" => "101",
            "qpbx_destination" => "0521234567",
            "sip_call_id" => "leg-a",
            "start_epoch" => "1795800000",
            "end_epoch" => "1795800010",
            "answer_epoch" => "1795800001",
            "billsec" => "9",
            "hangup_cause" => "NORMAL_CLEARING",
            "rtp_audio_in_media_packet_count" => "0",
            "rtp_audio_out_media_packet_count" => "480",
            "read_codec" => "PCMA"
          }
        })
      ],
      %{t.id => t.timezone}
    )

    phone = {{198, 51, 100, 7}, 5060}
    edge = {{203, 0, 113, 5}, 5060}

    Collector.ingest(
      packet(phone, edge, "INVITE sip:0521234567@#{t.sip_domain} SIP/2.0", 0, t.sip_domain)
    )

    Collector.ingest(
      packet(
        {{127, 0, 0, 1}, 5060},
        {{127, 0, 0, 1}, 5080},
        "INVITE sip:0521234567@#{t.sip_domain} SIP/2.0",
        3,
        t.sip_domain
      )
    )

    Collector.ingest(packet(edge, phone, "SIP/2.0 200 OK", 800, t.sip_domain))

    Collector.ingest(
      packet(phone, edge, "ACK sip:0521234567@#{t.sip_domain} SIP/2.0", 850, t.sip_domain)
    )

    Collector.flush()
    %{t: t, uuid: uuid}
  end

  test "tenant admin: the ladder (its side only), the audio, downloads; a user cannot", %{
    conn: conn,
    t: t,
    uuid: uuid
  } do
    {conn, admin} = signed_in(conn, user_fixture(t, "tenant_admin"))
    {:ok, _, html} = live(conn, ~p"/app/calls")
    assert html =~ ~s(href="/app/calls/#{uuid}")

    {:ok, view, html} = live(conn, ~p"/app/calls/#{uuid}")
    assert html =~ "Phone 101" and html =~ "Q-PBX" and not (html =~ "FreeSWITCH")
    assert html =~ "INVITE" and html =~ "200 OK" and html =~ "+0.800"
    assert html =~ "No audio arrived from this side."
    # The hint: one-way audio from the phone, in words.
    assert html =~ "No audio reached Q-PBX from Phone"
    refute html =~ "127.0.0.1"
    assert has_element?(view, "#download-pcap")

    text = conn |> get(~p"/app/calls/#{uuid}/trace?format=text") |> response(200)
    assert text =~ "198.51.100.7:5060 -> 203.0.113.5:5060" and not (text =~ "127.0.0.1")
    pcap = conn |> get(~p"/app/calls/#{uuid}/trace?format=pcap") |> response(200)
    assert <<0xA1B2C3D4::32, _::binary>> = pcap

    # Another tenant's admin: nothing.
    _ = admin

    {other, _} =
      signed_in(build_conn(), user_fixture(tenant_fixture(), "tenant_admin"))

    assert other |> get(~p"/app/calls/#{uuid}/trace?format=text") |> response(404)
    {:ok, _, html} = live(other, ~p"/app/calls/#{uuid}")
    assert html =~ "No record of this call yet"
  end

  test "a brand's name instead of ours: page, text, API, both languages", c do
    {r, _} = reseller_admin_fixture(%{plan_ids: [c.t.plan_id]})
    {:ok, r} = Core.update_reseller_brand(r, %{product_name: "Acme Voice"}, {:system, "t"})
    {:ok, t} = Core.update_tenant(c.t, %{reseller_id: r.id}, {:system, "t"})
    {conn, _} = signed_in(c.conn, user_fixture(t, "tenant_admin"))

    {:ok, view, html} = live(conn, ~p"/app/calls/#{c.uuid}")
    assert html =~ "No audio reached Acme Voice from Phone"
    assert view |> element("#ladder") |> render() =~ "Acme Voice"

    text = conn |> get(~p"/app/calls/#{c.uuid}/trace?format=text") |> response(200)
    token = api_token_fixture(Core.scope_for(user_fixture(t)), ["read"])
    key = put_req_header(build_conn(), "authorization", "Bearer " <> token)
    api = key |> get("/v1/calls/#{c.uuid}/trace") |> response(200)
    api_text = key |> get("/v1/calls/#{c.uuid}/trace?format=text") |> response(200)
    {:ok, _, ar} = conn |> get(~p"/locale/ar") |> recycle() |> live(~p"/app/calls/#{c.uuid}")

    for body <- [html, text, api, api_text, ar] do
      assert body =~ "Acme Voice"
      refute body =~ "Q-PBX"
      refute body =~ "%{product}"
    end
  end

  test "a device's state and what to do about it name the brand" do
    alias QPBX.Web.DiagnosisText

    for text <- [
          DiagnosisText.state(%{state: :not_answering}, "Etc/UTC", "Acme Voice"),
          DiagnosisText.state(%{state: :expired, since: DateTime.utc_now()}, nil, "Acme Voice"),
          DiagnosisText.advice(:forbidden, false, "Acme Voice"),
          DiagnosisText.advice(:no_answer, true, "Acme Voice"),
          DiagnosisText.advice(:no_answer, false, "Acme Voice")
        ],
        do: assert(text =~ "Acme Voice" and not (text =~ "Q-PBX"))
  end

  test "how the call ended is in the reader's language", %{conn: conn, t: t, uuid: uuid} do
    {conn, _} = signed_in(conn, user_fixture(t, "tenant_admin"))
    {:ok, _, html} = live(conn, ~p"/app/calls/#{uuid}")
    assert html =~ "Answered" and not (html =~ ~r/>\s*answered\s*</)

    {:ok, _, html} = conn |> get(~p"/locale/ar") |> recycle() |> live(~p"/app/calls/#{uuid}")
    assert html =~ ~s(dir="rtl") and html =~ "تم الرد"
    refute html =~ ~r/>\s*(answered|Answered)\s*</
  end

  test "platform admin: everything, FreeSWITCH included, opened by id", %{conn: conn, uuid: uuid} do
    {conn, _} = signed_in(conn, platform_admin_fixture())
    {:ok, view, _} = live(conn, ~p"/platform/calls")

    assert {:error, {:live_redirect, %{to: to}}} =
             view |> form("#open-call", call: %{id: uuid}) |> render_submit()

    {:ok, _, html} = live(conn, to)
    assert html =~ "FreeSWITCH" and html =~ "127.0.0.1"
  end

  test "API: the trace as JSON, text or pcap", %{t: t, uuid: uuid} do
    {:ok, _, token} =
      Core.create_api_key(
        Core.scope_for(user_fixture(t)),
        %{name: "k", scopes: ["read"]},
        {:system, "t"}
      )

    conn = build_conn() |> put_req_header("authorization", "Bearer " <> token)

    assert %{
             "data" => %{
               "parties" => [%{"name" => "Phone 101"}, %{"name" => "Q-PBX"}],
               "messages" => [_, _, _],
               "hints" => [%{"key" => "one_way", "level" => "problem"}],
               "legs" => [%{"audio" => %{"codec" => "PCMA"}}]
             }
           } =
             conn |> get("/v1/calls/#{uuid}/trace") |> json_response(200)

    assert conn |> get("/v1/calls/#{uuid}/trace?format=text") |> response(200) =~ "INVITE"
    assert conn |> get("/v1/calls/#{Ecto.UUID.generate()}/trace") |> json_response(404)
  end

  test "the path it took: in words on the page and in the API, its own company only", %{
    conn: conn,
    t: t,
    uuid: uuid
  } do
    at = "2026-11-30T10:00:00.000Z"

    steps = [
      %{type: "number", number: "+97221234567"},
      %{type: "time_condition", name: "Office", result: "closed"},
      %{type: "ring", numbers: ["101", "102"], trunk: nil, result: "answered", by: "102"},
      %{type: "refused", cause: "CALL_REJECTED", name: nil}
    ]

    Repo.insert!(%QPBX.Telephony.CallPath{
      call_uuid: uuid,
      tenant_id: t.id,
      steps: Enum.map(steps, &Map.put(&1, :at, at))
    })

    {conn, _} = signed_in(conn, user_fixture(t, "tenant_admin"))
    {:ok, view, _} = live(conn, ~p"/app/calls/#{uuid}")
    html = view |> element("#call-path") |> render()
    assert html =~ "Time condition Office: closed" and html =~ "answered"

    token = api_token_fixture(Core.scope_for(user_fixture(t)), ["read"])
    conn = build_conn() |> put_req_header("authorization", "Bearer " <> token)
    %{"data" => %{"path" => path}} = conn |> get("/v1/calls/#{uuid}/trace") |> json_response(200)

    assert Enum.map(path, & &1["text"]) == [
             "Came in on +97221234567",
             "Time condition Office: closed",
             "Rang 101, 102: 102 answered",
             "Refused"
           ]

    assert Telephony.call_trace(Core.scope_for(user_fixture(tenant_fixture())), uuid) == nil
  end

  test "calls with a problem: the filter finds this one, not a clean call", %{
    conn: conn,
    t: t,
    uuid: uuid
  } do
    clean = Ecto.UUID.generate()

    Cdrs.insert_batch(
      [
        Cdrs.from_json(%{
          "variables" => %{
            "uuid" => clean,
            "call_uuid" => clean,
            "qpbx_tenant" => t.id,
            "start_epoch" => "1795800100",
            "answer_epoch" => "1795800101",
            "end_epoch" => "1795800110",
            "billsec" => "9",
            "hangup_cause" => "NORMAL_CLEARING",
            "rtp_audio_in_media_packet_count" => "450"
          }
        })
      ],
      %{t.id => t.timezone}
    )

    {conn, _} = signed_in(conn, user_fixture(t, "tenant_admin"))
    {:ok, _, html} = live(conn, ~p"/app/calls?#{%{problems: "1"}}")
    assert html =~ uuid and not (html =~ clean)
  end

  test "registration history: a wrong password, then registered; the API says the same", %{
    conn: conn,
    t: t
  } do
    s = Core.scope_for(user_fixture(t, "tenant_admin"))
    {:ok, ext} = Core.create_extension(s, %{number: "101", name: "Dana"}, {:system, "t"})
    {:ok, _, _} = Core.add_device(s, ext, %{label: "desk", kind: "desk_phone"}, {:system, "t"})
    ext = Core.get_extension!(s, ext.id)
    [d] = ext.devices
    user = d.sip_credential.username
    QPBX.Telephony.Cache.clear()

    reg = fn cseq, first, sec, extra ->
      Hep.encode(%{
        src: {{198, 51, 100, 7}, 5060},
        dst: {{203, 0, 113, 5}, 5060},
        at: DateTime.add(DateTime.utc_now(), sec - 120),
        payload:
          "#{first}\r\nFrom: <sip:#{user}@#{t.sip_domain}>;tag=1\r\nTo: <sip:#{user}@#{t.sip_domain}>\r\n" <>
            "Call-ID: reg-1\r\nCSeq: #{cseq} REGISTER\r\nUser-Agent: Grandstream GXP2170\r\n#{extra}\r\n"
      })
    end

    auth = ~s(Authorization: Digest username="#{user}", realm="x", response="r"\r\n)

    for p <- [
          reg.(1, "REGISTER sip:#{t.sip_domain} SIP/2.0", 0, auth),
          reg.(1, "SIP/2.0 401 Unauthorized", 0, ""),
          reg.(2, "REGISTER sip:#{t.sip_domain} SIP/2.0", 10, auth),
          reg.(2, "SIP/2.0 200 OK", 10, "Contact: <sip:x@198.51.100.7>;expires=3600\r\n")
        ],
        do: Collector.ingest(p)

    Collector.flush()

    {conn, _} = signed_in(conn, user_fixture(t, "tenant_admin"))
    {:ok, _, html} = live(conn, ~p"/app/extensions/#{ext.id}")
    assert html =~ "Registration history"
    {:ok, _, html} = live(conn, ~p"/app/extensions/#{ext.id}/registrations")

    assert html =~ "Registered until" and html =~ "Wrong password" and
             html =~ "Grandstream GXP2170"

    {:ok, _, token} = Core.create_api_key(s, %{name: "k", scopes: ["read"]}, {:system, "t"})

    assert %{
             "data" => [
               %{
                 "state" => %{"state" => "registered"},
                 "attempts" => [%{"result" => "registered"}, %{"result" => "wrong_password"}]
               }
             ]
           } =
             build_conn()
             |> put_req_header("authorization", "Bearer " <> token)
             |> get("/v1/extensions/#{ext.id}/registrations")
             |> json_response(200)
  end
end
