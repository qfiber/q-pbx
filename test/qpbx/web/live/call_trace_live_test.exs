defmodule QPBX.Web.CallTraceLiveTest do
  @moduledoc "A call's diagnosis: the ladder and audio for a tenant admin and a platform admin; downloads; the API."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.{Core, Repo}
  alias QPBX.Telephony.Cdrs
  alias QPBX.Telephony.Trace.{Collector, Hep}

  defp signed_in(conn, account, login_path) do
    secret = Core.new_totp_secret()
    {:ok, account} = Core.enable_totp(account, secret, totp_code(secret, -1))
    Repo.update!(Ecto.Changeset.change(account, totp_last_used_at: ~U[2000-01-01 00:00:00Z]))
    conn = post(conn, login_path, login: %{email: account.email, password: password()})
    {recycle(post(recycle(conn), ~p"/2fa", totp: %{code: totp_code(secret)})), account}
  end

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
    Application.put_env(:qpbx, QPBX.Telephony.Traces, service_ips: ["203.0.113.5"])
    on_exit(fn -> Application.delete_env(:qpbx, QPBX.Telephony.Traces) end)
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
    Collector.flush()
    %{t: t, uuid: uuid}
  end

  test "tenant admin: the ladder (its side only), the audio, downloads; a user cannot", %{
    conn: conn,
    t: t,
    uuid: uuid
  } do
    {conn, admin} = signed_in(conn, user_fixture(t, "tenant_admin"), ~p"/login")
    {:ok, _, html} = live(conn, ~p"/app/calls")
    assert html =~ ~s(href="/app/calls/#{uuid}")

    {:ok, view, html} = live(conn, ~p"/app/calls/#{uuid}")
    assert html =~ "Phone 101" and html =~ "Q-PBX" and not (html =~ "FreeSWITCH")
    assert html =~ "INVITE" and html =~ "200 OK" and html =~ "+0.800"
    assert html =~ "No audio arrived from this side."
    refute html =~ "127.0.0.1"
    assert has_element?(view, "#download-pcap")

    text = conn |> get(~p"/app/calls/#{uuid}/trace?format=text") |> response(200)
    assert text =~ "198.51.100.7:5060 -> 203.0.113.5:5060" and not (text =~ "127.0.0.1")
    pcap = conn |> get(~p"/app/calls/#{uuid}/trace?format=pcap") |> response(200)
    assert <<0xA1B2C3D4::32, _::binary>> = pcap

    # Another tenant's admin: nothing.
    _ = admin

    {other, _} =
      signed_in(build_conn(), user_fixture(tenant_fixture(), "tenant_admin"), ~p"/login")

    assert other |> get(~p"/app/calls/#{uuid}/trace?format=text") |> response(404)
    {:ok, _, html} = live(other, ~p"/app/calls/#{uuid}")
    assert html =~ "No record of this call yet"
  end

  test "platform admin: everything, FreeSWITCH included, opened by id", %{conn: conn, uuid: uuid} do
    {conn, _} = signed_in(conn, platform_admin_fixture(), ~p"/platform/login")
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
               "messages" => [_, _],
               "legs" => [%{"audio" => %{"codec" => "PCMA"}}]
             }
           } =
             conn |> get("/v1/calls/#{uuid}/trace") |> json_response(200)

    assert conn |> get("/v1/calls/#{uuid}/trace?format=text") |> response(200) =~ "INVITE"
    assert conn |> get("/v1/calls/#{Ecto.UUID.generate()}/trace") |> json_response(404)
  end
end
