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
      send(pid, {:pushed, conn.request_path, Map.new(conn.req_headers), Jason.decode!(body)})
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

    url = "https://127.0.0.1:#{port}/api/v1/push/notify"
    {:ok, _} = Core.update_platform_settings(%{push_provider: "gateway", push_url: url}, @actor)
    t = tenant_fixture()
    admin = user_fixture(t, "tenant_admin")
    scope = Core.scope_for(admin)
    {:ok, _} = Core.put_push_settings(scope, %{push_token: "meow_pbx_test"}, @actor)
    %{t: t, admin: admin, scope: scope}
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
end
