defmodule QPBX.Notify.PushTest do
  @moduledoc "Push through a fake HTTPS gateway with a tenant's own token: wake, cancel, notifications, the check, the breaker, the settings."
  use QPBX.DataCase, async: false
  use Oban.Testing, repo: QPBX.Repo
  import QPBX.Fixtures
  alias QPBX.{Core, Notify}
  alias QPBX.Notify.Push

  @actor {:system, "test"}

  defmodule Gateway do
    @moduledoc false
    # Answers with the status and body the test set and reports each request to the test.
    use Plug.Router
    plug :match
    plug :dispatch

    match _ do
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      [{:test, pid, status, answer}] = :ets.lookup(:qpbx_push_gateway, :test)
      # UnifiedPush bodies are encrypted: passed on as they are.
      body =
        case Jason.decode(body) do
          {:ok, json} -> json
          {:error, _} -> body
        end

      send(pid, {:pushed, conn.request_path, Map.new(conn.req_headers), body})
      send_resp(conn, status, answer)
    end
  end

  setup do
    k = [key: {:namedCurve, :secp256r1}, digest: :sha256]
    san = {:Extension, {2, 5, 29, 17}, false, [iPAddress: <<127, 0, 0, 1>>]}

    data =
      :public_key.pkix_test_data(%{
        server_chain: %{root: k, intermediates: [], peer: k ++ [extensions: [san]]},
        client_chain: %{root: k, intermediates: [], peer: k}
      })

    {:ok, pid} =
      start_supervised(
        {Bandit,
         plug: Gateway,
         scheme: :https,
         ip: {127, 0, 0, 1},
         port: 0,
         startup_log: false,
         thousand_island_options: [transport_options: data.server_config]}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(pid)

    if :ets.whereis(:qpbx_push_gateway) == :undefined,
      do: :ets.new(:qpbx_push_gateway, [:named_table, :public])

    answer(202, ~s({"sent":1,"failed":0,"removed":0}))

    ca = Path.join(System.tmp_dir!(), "qpbx-push-ca-#{System.unique_integer([:positive])}.pem")

    File.write!(
      ca,
      :public_key.pem_encode(
        for der <- data.client_config[:cacerts], do: {:Certificate, der, :not_encrypted}
      )
    )

    old = Application.get_env(:qpbx, QPBX.Integrations)
    Application.put_env(:qpbx, QPBX.Integrations, allow_cidrs: ["127.0.0.1"], ca_file: ca)
    Push.Breaker.reset()

    on_exit(fn ->
      Application.put_env(:qpbx, QPBX.Integrations, old || [])
      File.rm(ca)
    end)

    base = "https://127.0.0.1:#{port}"
    url = base <> "/api/v1/push/notify"
    {:ok, _} = Core.update_platform_settings(%{push_provider: "gateway", push_url: url}, @actor)
    t = tenant_fixture()
    admin = user_fixture(t, "tenant_admin")
    scope = Core.scope_for(admin)
    {:ok, _} = Core.put_push_settings(scope, %{push_token: "meow_pbx_test"}, @actor)
    %{t: t, admin: admin, scope: scope, base: base}
  end

  defp answer(status, body \\ ""),
    do: :ets.insert(:qpbx_push_gateway, {:test, self(), status, body})

  test "wake: the tenant's own token, no domain (as the FreePBX module), values filtered", %{t: t} do
    assert {:ok, %{sent: 1}} =
             Notify.push_wake(%{
               tenant_id: t.id,
               extension: "101",
               call_token: "qpbx-0123456789",
               caller_number: "052-111\n2222<x>",
               caller_name: "Dana\u0007"
             })

    assert_receive {:pushed, "/api/v1/push/notify", headers, body}
    assert headers["authorization"] == "Bearer meow_pbx_test"

    assert body == %{
             "extension" => "101",
             "callToken" => "qpbx-0123456789",
             "callerNumber" => "052-1112222x",
             "callerName" => "Dana "
           }
  end

  test "cancel; notifications only when switched on; the check", %{t: t} do
    assert :ok =
             Notify.push_cancel(%{
               tenant_id: t.id,
               extension: "101",
               call_token: "qpbx-0123456789",
               reason: "caller_gone"
             })

    assert_receive {:pushed, _, _,
                    %{
                      "extension" => "101",
                      "callToken" => "qpbx-0123456789",
                      "cancel" => "caller_gone"
                    }}

    n = %{tenant_id: t.id, extension: "101", id: "n1", kind: "voicemail", title: "t", body: "b"}
    assert {:error, :off} = Push.notify(n)
    {:ok, _} = Core.update_platform_settings(%{push_notifications: true}, @actor)
    assert {:ok, _} = Push.notify(n)

    assert_receive {:pushed, _, _,
                    %{
                      "notification" => %{
                        "id" => "n1",
                        "kind" => "voicemail",
                        "title" => "t",
                        "body" => "b"
                      }
                    }}

    answer(400)
    assert :ok = Notify.push_test(t.id)
    answer(401)
    assert {:error, "the gateway refused the token" <> _} = Notify.push_test(t.id)
  end

  test "five failures in a row pause push for a while", %{t: t} do
    answer(500)
    w = %{tenant_id: t.id, extension: "101", call_token: "qpbx-0123456789"}
    for _ <- 1..5, do: assert({:error, {:status, 500}} = Notify.push_wake(w))
    assert {:error, :paused} = Notify.push_wake(w)
    Push.Breaker.reset()
    answer(202, "{}")
    assert {:ok, %{sent: 0}} = Notify.push_wake(w)
  end

  test "a token goes only to the gateway host it was saved for; https only; off is off", %{
    t: t,
    scope: scope
  } do
    assert {:error, cs} = Core.update_platform_settings(%{push_url: "http://gw.test/x"}, @actor)
    assert cs.errors[:push_url]
    assert Notify.push_ready?(t.id)
    {:ok, _} = Core.update_platform_settings(%{push_url: "https://other.test/notify"}, @actor)
    refute Notify.push_ready?(t.id)
    w = %{tenant_id: t.id, extension: "1", call_token: "qpbx-0123456789"}
    assert {:error, :no_token} = Notify.push_wake(w)
    {:ok, _} = Core.put_push_settings(scope, %{push_token: "meow_pbx_other"}, @actor)
    assert Notify.push_ready?(t.id)
    {:ok, _} = Core.update_platform_settings(%{push_provider: "none"}, @actor)
    assert {:error, :off} = Notify.push_wake(w)
    {:ok, _} = Core.update_platform_settings(%{push_provider: "gateway"}, @actor)
    refute Notify.push_ready?(tenant_fixture().id)
    # An empty token keeps the saved one; nil removes it.
    {:ok, _} = Core.put_push_settings(scope, %{push_token: "", wait_seconds: 5}, @actor)
    assert %{push_token: "meow_pbx_other", wait_seconds: 5} = Core.push_settings(scope)
    {:ok, _} = Core.put_push_settings(scope, %{push_token: nil}, @actor)
    refute Notify.push_ready?(t.id)
    assert {:error, cs} = Core.put_push_settings(scope, %{wait_seconds: 60}, @actor)
    assert cs.errors[:wait_seconds]
  end

  test "a voicemail alert is pushed to the extension of its user; none without an extension",
       %{t: t, admin: admin, scope: scope} do
    {:ok, _} = Core.update_platform_settings(%{push_notifications: true}, @actor)
    {:ok, ext} = Core.create_extension(scope, %{number: "101", name: "Dana"}, @actor)

    {:ok, dana} =
      Core.invite_user(
        scope,
        %{name: "Dana", email: "dana-push@x.test", extension_id: ext.id},
        @actor
      )

    {:ok, _} =
      Notify.raise_alert(%{
        kind: "voicemail",
        key: "vm:1",
        title: "New voicemail from 050",
        message: "7 seconds",
        tenant_id: t.id,
        user_id: dana.id
      })

    {:ok, _} =
      Notify.raise_alert(%{
        kind: "voicemail",
        key: "vm:2",
        title: "New voicemail",
        message: "x",
        tenant_id: t.id,
        user_id: admin.id
      })

    assert [job] = all_enqueued(worker: QPBX.Notify.PushNotification)
    assert job.args["extension"] == "101"
    assert :ok = perform_job(QPBX.Notify.PushNotification, job.args)

    assert_receive {:pushed, _, _,
                    %{
                      "extension" => "101",
                      "notification" => %{
                        "kind" => "voicemail",
                        "title" => "New voicemail from 050",
                        "body" => "7 seconds"
                      }
                    }}

    assert [%{channel: "push", status: "sent", address: "101@" <> _}] =
             QPBX.Repo.all(from n in QPBX.Notify.Alerts.Notification, where: n.channel == "push")
  end

  describe "UnifiedPush (#28)" do
    # A phone's key pair and auth secret, and its subscription at the fake push server.
    defp phone(base, path) do
      {pub, priv} = :crypto.generate_key(:ecdh, :prime256v1)
      auth = :crypto.strong_rand_bytes(16)
      b = &Base.url_encode64(&1, padding: false)

      sub =
        Jason.encode!(%{endpoint: base <> path, keys: %{p256dh: b.(pub), auth: b.(auth)}})

      {sub, {pub, priv, auth}}
    end

    # RFC 8291 decryption, as the phone does it.
    defp decrypt(
           <<salt::binary-16, 4096::32, 65, as_pub::binary-65, sealed::binary>>,
           {pub, priv, auth}
         ) do
      hmac = &:crypto.mac(:hmac, :sha256, &1, &2)
      ecdh = :crypto.compute_key(:ecdh, as_pub, priv, :prime256v1)
      ikm = hmac.(hmac.(auth, ecdh), "WebPush: info" <> <<0>> <> pub <> as_pub <> <<1>>)
      prk = hmac.(salt, ikm)
      <<cek::binary-16, _::binary>> = hmac.(prk, "Content-Encoding: aes128gcm" <> <<0, 1>>)
      <<nonce::binary-12, _::binary>> = hmac.(prk, "Content-Encoding: nonce" <> <<0, 1>>)
      ct_len = byte_size(sealed) - 16
      <<ct::binary-size(ct_len), tag::binary-16>> = sealed
      plain = :crypto.crypto_one_time_aead(:aes_128_gcm, cek, nonce, ct, <<>>, tag, false)
      plain |> String.trim_trailing(<<2>>) |> Jason.decode!()
    end

    test "a device's address gets the call encrypted for it, besides the relay; cancel; 410 drops it",
         %{t: t, scope: scope, base: base} do
      {:ok, ext} = Core.create_extension(scope, %{number: "101", name: "Dana"}, @actor)
      {:ok, d, _} = Core.add_device(scope, ext, %{label: "mobile", kind: "mobile"}, @actor)
      {sub, keys} = phone(base, "/up/dana")
      {:ok, _} = Core.put_device_push(scope, d.id, sub, @actor)
      # Saving an address turns on waking for its extension.
      assert Core.get_extension!(scope, ext.id).push_wake

      w = %{
        tenant_id: t.id,
        extension: "101",
        call_token: "qpbx-0123456789",
        caller_number: "0501234567"
      }

      assert {:ok, %{sent: 2}} = Notify.push_wake(w)
      assert_receive {:pushed, "/api/v1/push/notify", _, %{"extension" => "101"}}
      assert_receive {:pushed, "/up/dana", headers, body}
      assert headers["content-encoding"] == "aes128gcm" and headers["urgency"] == "high"
      assert headers["ttl"] == "30"

      assert %{
               "v" => "1",
               "type" => "call",
               "callToken" => "qpbx-0123456789",
               "callerNumber" => "0501234567",
               "callerName" => "",
               "sipDomain" => domain,
               "extension" => "101-mobile",
               "sentAt" => _
             } = decrypt(body, keys)

      assert domain == t.sip_domain

      assert :ok = Notify.push_cancel(Map.put(w, :reason, "timeout"))
      assert_receive {:pushed, "/up/dana", _, body}
      assert %{"type" => "cancel", "reason" => "timeout"} = decrypt(body, keys)

      # The push server forgot the address: dropped, and the next wake-up skips it.
      answer(410)
      _ = Notify.push_wake(w)
      refute Core.device_push?(Core.get_device(scope, d.id))
    end

    test "a tenant with only UnifiedPush phones can wake them; a ring group's members too",
         %{scope: scope, base: base} do
      other = tenant_fixture()
      s2 = Core.scope_for(user_fixture(other, "tenant_admin"))
      refute Notify.push_ready?(other.id)

      for n <- ~w(201 202) do
        {:ok, ext} = Core.create_extension(s2, %{number: n, name: n}, @actor)
        {:ok, d, _} = Core.add_device(s2, ext, %{label: "", kind: "mobile"}, @actor)
        {sub, _} = phone(base, "/up/" <> n)
        {:ok, _} = Core.put_device_push(s2, d.id, sub, @actor)
      end

      assert Notify.push_ready?(other.id)
      w = %{tenant_id: other.id, extension: "201, 202", call_token: "qpbx-0123456789"}
      assert {:ok, %{sent: 2}} = Notify.push_wake(w)
      assert_receive {:pushed, "/up/201", _, _}
      assert_receive {:pushed, "/up/202", _, _}
      refute_receive {:pushed, "/api/v1/push/notify", _, _}
      _ = scope
    end

    test "RFC 8291 Appendix A: the same keys, salt and message give the same body" do
      d = &Base.url_decode64!(&1, padding: false)

      sender =
        :crypto.generate_key(
          :ecdh,
          :prime256v1,
          d.("yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw")
        )

      body =
        Push.WebPush.encrypt(
          "When I grow up, I want to be a watermelon",
          "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4",
          "BTBZMqHH6r4Tts7J_aSIgg",
          sender,
          d.("DGv6ra1nlYgDCS1FRnbzlw")
        )

      assert Base.url_encode64(body, padding: false) ==
               "DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8w" <>
                 "EqKK6PBru3jl7A_yl95bQpu6cVPTpK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN"
    end
  end
end
