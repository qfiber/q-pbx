defmodule QPBX.Web.Api.ResourcesTest do
  @moduledoc "A request for every /v1 resource and action, through the same Core functions the portal uses."
  use QPBX.Web.ConnCase, async: false
  use Oban.Testing, repo: QPBX.Repo
  import QPBX.Fixtures
  alias QPBX.{Core, Telephony}

  @actor {:system, "test"}
  @mp3 <<"ID3", 4, 0, 0, 0, 0, 0, 0>> <> :binary.copy(<<9>>, 64)

  # {status, decoded body (nil when empty)}
  defp api(token, method, path, body \\ nil) do
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("accept", "application/json")

    conn =
      case body do
        {:raw, type, bin} ->
          conn |> put_req_header("content-type", type) |> dispatch(@endpoint, method, path, bin)

        nil ->
          dispatch(conn, @endpoint, method, path)

        map ->
          conn
          |> put_req_header("content-type", "application/json")
          |> dispatch(@endpoint, method, path, Jason.encode!(map))
      end

    {conn.status, if(conn.resp_body in ["", nil], do: nil, else: Jason.decode!(conn.resp_body))}
  end

  setup do
    plat = Core.scope_for(platform_admin_fixture())
    t = tenant_fixture()
    scope = Core.scope_for(user_fixture(t))

    %{
      t: t,
      scope: scope,
      ptok: api_token_fixture(plat, ~w(read write admin)),
      tok: api_token_fixture(scope, ~w(read write admin)),
      plat: plat
    }
  end

  describe "platform" do
    test "tenants: list, create with admin, get, change; users, admin, setup link, sign out", %{
      ptok: k,
      t: t
    } do
      plan = plan_fixture()
      assert {200, %{"data" => [_ | _]}} = api(k, :get, "/v1/tenants")

      body = %{
        name: "New Co",
        slug: "newco#{unique()}",
        timezone: "Asia/Jerusalem",
        locale: "ar",
        voice_language: "he",
        plan_id: plan.id,
        admin: %{name: "Boss", email: "boss#{unique()}@x.test"}
      }

      assert {201, %{"data" => %{"id" => id, "locale" => "ar", "voice_language" => "he"}}} =
               api(k, :post, "/v1/tenants", body)

      assert_enqueued(worker: QPBX.Notify.SetupLinkEmail)

      assert {422, %{"error" => %{"details" => %{"admin" => %{"email" => _}}}}} =
               api(k, :post, "/v1/tenants", %{
                 body
                 | slug: "x#{unique()}",
                   admin: %{name: "A", email: "nope"}
               })

      assert {200, %{"data" => %{"name" => "New Co"}}} = api(k, :get, "/v1/tenants/#{id}")

      assert {200, %{"data" => %{"name" => "Renamed"}}} =
               api(k, :patch, "/v1/tenants/#{id}", %{name: "Renamed"})

      assert {200, %{"data" => [%{"role" => "tenant_admin", "email" => _} = u]}} =
               api(k, :get, "/v1/tenants/#{id}/users")

      refute Map.has_key?(u, "hashed_password")

      # Admins are made in the portal: no key adds one, or clears a user's 2FA.
      assert {404, _} =
               api(k, :post, "/v1/tenants/#{id}/users", %{name: "Two", email: "t@x.test"})

      assert {404, _} = api(k, :post, "/v1/tenants/#{id}/users/#{u["id"]}/reset-2fa")

      assert {204, nil} = api(k, :post, "/v1/tenants/#{id}/users/#{u["id"]}/setup-link")
      assert {204, nil} = api(k, :post, "/v1/tenants/#{id}/users/#{u["id"]}/sign-out")
      assert {404, _} = api(k, :post, "/v1/tenants/#{t.id}/users/#{u["id"]}/sign-out")
    end

    test "emails: list, reword, refuse a broken one, back to built-in; tenant keys get nothing",
         %{
           ptok: k,
           tok: tk
         } do
      assert {200, %{"data" => list}} = api(k, :get, "/v1/email-templates")
      assert Enum.any?(list, &(&1["kind"] == "setup_link" and &1["required"] == ["url"]))

      assert {200, %{"data" => %{"edited" => true, "subject" => "Hi"}}} =
               api(k, :put, "/v1/email-templates/voicemail/en", %{
                 subject: "Hi",
                 body: "From {caller}"
               })

      assert {422, _} =
               api(k, :put, "/v1/email-templates/setup_link/en", %{subject: "Hi", body: "no link"})

      assert {404, _} = api(k, :put, "/v1/email-templates/nope/en", %{subject: "Hi", body: "x"})
      assert {204, nil} = api(k, :delete, "/v1/email-templates/voicemail/en")
      assert {status, _} = api(tk, :get, "/v1/email-templates")
      assert status in [401, 403]
    end

    test "plans: list, create, get, change", %{ptok: k} do
      assert {201, %{"data" => %{"id" => id}}} =
               api(k, :post, "/v1/plans", %{name: "Gold#{unique()}", max_extensions: 5})

      assert {200, %{"data" => %{"max_extensions" => 5}}} = api(k, :get, "/v1/plans/#{id}")

      assert {200, %{"data" => %{"max_extensions" => 9}}} =
               api(k, :patch, "/v1/plans/#{id}", %{max_extensions: 9})

      assert {200, %{"data" => plans}} = api(k, :get, "/v1/plans?limit=200")
      assert Enum.any?(plans, &(&1["id"] == id))
    end

    test "trunks: create, get, list, change, delete; no password back", %{ptok: k} do
      body = %{
        name: "Carrier",
        auth_mode: "registration",
        username: "u",
        password: "secret-pw",
        addresses: [%{host: "sip.example.net"}]
      }

      assert {201, %{"data" => %{"id" => id} = trunk}} = api(k, :post, "/v1/trunks", body)
      refute inspect(trunk) =~ "secret-pw"
      assert [%{"host" => "sip.example.net"}] = trunk["addresses"]
      assert {200, %{"data" => %{"name" => "Carrier"}}} = api(k, :get, "/v1/trunks/#{id}")
      assert {200, %{"data" => [_]}} = api(k, :get, "/v1/trunks")

      assert {200, %{"data" => %{"max_channels" => 30}}} =
               api(k, :patch, "/v1/trunks/#{id}", %{max_channels: 30})

      assert {204, nil} = api(k, :delete, "/v1/trunks/#{id}")
    end

    test "numbers: add, assign, change, remove; a tenant points its own", %{
      ptok: k,
      tok: tk,
      t: t,
      scope: scope
    } do
      {:ok, trunk} =
        Core.create_trunk(
          %Core.Scope{kind: :platform},
          %{name: "T", auth_mode: "ip", addresses: [%{host: "203.0.113.9"}]},
          @actor
        )

      assert {201, %{"data" => %{"id" => id}}} =
               api(k, :post, "/v1/numbers", %{number: "+97221234567", trunk_id: trunk.id})

      assert {422, _} = api(k, :post, "/v1/numbers", %{number: "02-123", trunk_id: trunk.id})

      assert {200, %{"data" => %{"tenant_id" => tid}}} =
               api(k, :patch, "/v1/numbers/#{id}", %{tenant_id: t.id})

      assert tid == t.id
      assert {200, %{"data" => [_]}} = api(k, :get, "/v1/numbers")

      {:ok, ext} = Core.create_extension(scope, %{number: "101", name: "A"}, @actor)
      assert {200, %{"data" => [%{"id" => ^id}]}} = api(tk, :get, "/v1/numbers")

      assert {200, %{"data" => %{"destination_id" => eid}}} =
               api(tk, :put, "/v1/numbers/#{id}/destination", %{
                 destination_type: "extension",
                 destination_id: ext.id
               })

      assert eid == ext.id
      assert {200, _} = api(tk, :get, "/v1/numbers/#{id}")
      assert {403, _} = api(tk, :delete, "/v1/numbers/#{id}")
      assert {204, nil} = api(k, :delete, "/v1/numbers/#{id}")
    end

    test "number classes, emergency routes, number format", %{t: t, ptok: k, tok: tk} do
      {:ok, trunk} =
        Core.create_trunk(
          %Core.Scope{kind: :platform},
          %{name: "T", auth_mode: "ip", addresses: [%{host: "203.0.113.8"}]},
          @actor
        )

      assert {201, %{"data" => %{"id" => cid}}} =
               api(k, :post, "/v1/number-classes", %{prefix: "+9725", class: "mobile"})

      assert {200, %{"data" => [_ | _]}} = api(k, :get, "/v1/number-classes")
      assert {204, nil} = api(k, :delete, "/v1/number-classes/#{cid}")

      assert {200, %{"data" => %{"id" => sid, "numbers" => ["1XX"]}}} =
               api(k, :put, "/v1/special-numbers", %{country_code: "44", numbers: ["1XX"]})

      assert {200, %{"data" => [%{"country_code" => "44"}]}} = api(k, :get, "/v1/special-numbers")
      assert {204, nil} = api(k, :delete, "/v1/special-numbers/#{sid}")

      assert {201, %{"data" => %{"id" => eid}}} =
               api(k, :post, "/v1/emergency-routes", %{number: "100", trunk_id: trunk.id})

      assert {200, %{"data" => [_]}} = api(k, :get, "/v1/emergency-routes")
      assert {204, nil} = api(k, :delete, "/v1/emergency-routes/#{eid}")

      assert {200, %{"data" => %{"country_code" => "972", "area_code" => "3"}}} =
               api(k, :put, "/v1/number-format", %{country_code: "972", area_code: "3"})

      assert {200, %{"data" => %{"area_code" => "4"}}} =
               api(tk, :put, "/v1/number-format", %{country_code: "972", area_code: "4"})

      assert {200, %{"data" => %{"area_code" => "4"}}} = api(tk, :get, "/v1/number-format")
      assert {204, nil} = api(tk, :delete, "/v1/number-format")
      assert {200, %{"data" => %{"area_code" => "3"}}} = api(tk, :get, "/v1/number-format")
      assert {403, _} = api(k, :delete, "/v1/number-format")

      # The company's country: the platform's to set.
      assert {422, _} = api(tk, :put, "/v1/number-format", %{country_code: "44"})
      path = "/v1/tenants/#{t.id}/number-format"
      assert {403, _} = api(tk, :put, path, %{country_code: "44"})

      assert {200, %{"data" => %{"country_code" => "44"}}} =
               api(k, :put, path, %{country_code: "44"})

      assert {200, %{"data" => %{"country_code" => "44"}}} = api(tk, :get, "/v1/number-format")
      assert {422, _} = api(tk, :delete, "/v1/number-format")
      assert {204, nil} = api(k, :delete, path)
      assert {200, %{"data" => %{"country_code" => "972"}}} = api(k, :get, path)
    end

    test "firewall, protection, fraud", %{ptok: k} do
      assert {201, %{"data" => %{"id" => id}}} =
               api(k, :post, "/v1/firewall", %{
                 kind: "block",
                 scope: "all",
                 cidr: "198.51.100.7",
                 reason: "abuse"
               })

      assert {200, %{"data" => entries}} = api(k, :get, "/v1/firewall")
      assert Enum.any?(entries, &(&1["id"] == id))
      assert {204, nil} = api(k, :delete, "/v1/firewall/#{id}")

      assert {201, %{"data" => %{"scope" => "login"}}} =
               api(k, :post, "/v1/firewall", %{
                 kind: "allow",
                 scope: "login",
                 cidr: "198.51.100.8",
                 reason: "office"
               })

      _ = QPBX.Firewall.sync_status()

      assert {200, %{"data" => %{"ban_seconds" => _}}} = api(k, :get, "/v1/protection")

      assert {200, %{"data" => %{"ban_seconds" => 900}}} =
               api(k, :patch, "/v1/protection", %{ban_seconds: 900})

      assert {200, %{"data" => _, "next_cursor" => nil}} = api(k, :get, "/v1/protection/bans")
      assert {204, nil} = api(k, :delete, "/v1/protection/bans/198.51.100.8")

      assert {200, %{"data" => %{"replies_per_day" => 5}}} = api(k, :get, "/v1/fax-mail")

      assert {200, %{"data" => %{"block_minutes" => 30}}} =
               api(k, :patch, "/v1/fax-mail", %{block_minutes: 30})

      assert {422, _} = api(k, :patch, "/v1/fax-mail", %{block_minutes: 1})

      assert {200, %{"data" => %{"login_failures" => 5}}} = api(k, :get, "/v1/platform-limits")

      assert {200, %{"data" => %{"login_failures" => 4, "crashes" => 3}}} =
               api(k, :patch, "/v1/platform-limits", %{login_failures: 4})

      assert {422, _} = api(k, :patch, "/v1/platform-limits", %{session_hours: 24})

      # The directory's own only there.
      {200, %{"data" => limits}} = api(k, :get, "/v1/platform-limits")
      refute Map.has_key?(limits, "directory_names_per_cell")
      refute Map.has_key?(limits, "directory_taken_per_organization")
      refute Map.has_key?(limits, "move_mbit_per_second")
      QPBX.DirectoryNginx.setup_directory()

      QPBX.Directory.Reservations.joined()

      assert {200, %{"data" => limits}} = api(k, :get, "/v1/platform-limits")

      assert %{
               "directory_names_per_cell" => 200_000,
               "directory_taken_per_organization" => 100,
               "move_mbit_per_second" => 50
             } =
               limits

      assert {200, %{"data" => %{"block_hours" => _}}} = api(k, :get, "/v1/fraud")

      assert {200, %{"data" => %{"block_hours" => 6}}} =
               api(k, :patch, "/v1/fraud", %{block_hours: 6})

      assert {200, %{"data" => []}} = api(k, :get, "/v1/fraud/blocks")
      # Lifting is idempotent: an unknown or already lifted block is fine.
      assert {204, nil} = api(k, :delete, "/v1/fraud/blocks/#{Ecto.UUID.generate()}")
    end

    test "alerts: list and filter, acknowledge, resolve, delivery log, resend, test; channels; mandatory categories",
         %{ptok: pk, tok: k, t: t, scope: scope, plat: plat} do
      {:ok, a} =
        QPBX.Notify.raise_alert(%{
          kind: "fraud_block",
          key: "f1",
          tenant_id: t.id,
          title: "Blocked",
          message: "m"
        })

      assert {200, %{"data" => [%{"id" => id, "state" => "open"}]}} =
               api(k, :get, "/v1/alerts?severity=critical")

      assert id == a.id
      assert {200, %{"data" => []}} = api(k, :get, "/v1/alerts?state=resolved")

      assert {200, %{"data" => %{"state" => "acknowledged"}}} =
               api(k, :post, "/v1/alerts/#{id}/acknowledge")

      assert {200,
              %{"data" => %{"id" => ^id, "state" => "acknowledged", "acknowledged_by" => by}}} =
               api(k, :get, "/v1/alerts/#{id}")

      assert by =~ "API key"

      assert {422, _} = api(k, :post, "/v1/alerts/#{id}/acknowledge")
      assert {200, %{"data" => log}} = api(k, :get, "/v1/alerts/#{id}/notifications")
      email = Enum.find(log, &(&1["channel"] == "email"))
      refute Map.has_key?(email, "ack_token_hash")

      assert {201, %{"data" => %{"status" => "pending"}}} =
               api(k, :post, "/v1/notifications/#{email["id"]}/resend")

      assert {200, %{"data" => %{"state" => "resolved"}}} =
               api(k, :post, "/v1/alerts/#{id}/resolve")

      assert {201, %{"data" => %{"kind" => "test", "category" => "health"}}} =
               api(k, :post, "/v1/alerts/test", %{category: "health"})

      assert {422, _} = api(k, :post, "/v1/alerts/test", %{category: "weather"})

      other =
        api_token_fixture(Core.scope_for(user_fixture(tenant_fixture())), ~w(read write admin))

      assert {404, _} = api(other, :get, "/v1/alerts/#{id}")
      assert {404, _} = api(other, :post, "/v1/notifications/#{email["id"]}/resend")
      assert {200, %{"data" => platform_view}} = api(pk, :get, "/v1/alerts")
      assert Enum.any?(platform_view, &(&1["id"] == id))

      old = Application.get_env(:qpbx, QPBX.Integrations)
      Application.put_env(:qpbx, QPBX.Integrations, [])
      on_exit(fn -> Application.put_env(:qpbx, QPBX.Integrations, old || []) end)

      assert {201, %{"data" => %{"id" => cid}, "secret" => "whsec_" <> _}} =
               api(k, :post, "/v1/alert-channels", %{
                 kind: "webhook",
                 address: "https://1.1.1.1/a",
                 categories: ["security"],
                 format: "alertmanager"
               })

      assert {201, %{"secret" => nil}} =
               api(k, :post, "/v1/alert-channels", %{
                 kind: "email",
                 address: "it@acme.test",
                 categories: ["usage"]
               })

      assert {422, _} =
               api(k, :post, "/v1/alert-channels", %{
                 kind: "webhook",
                 address: "https://192.168.1.1/",
                 categories: ["usage"]
               })

      assert {200, %{"data" => [_, _]}} = api(k, :get, "/v1/alert-channels")

      assert {200, %{"data" => %{"enabled" => false}}} =
               api(k, :patch, "/v1/alert-channels/#{cid}", %{enabled: false})

      assert {404, _} = api(other, :delete, "/v1/alert-channels/#{cid}")
      assert {204, nil} = api(k, :delete, "/v1/alert-channels/#{cid}")
      assert {403, _} = api(api_token_fixture(scope, ~w(read write)), :get, "/v1/alert-channels")

      assert {403, _} = api(k, :put, "/v1/alert-rules", %{categories: ["security"]})

      assert {200, %{"data" => ["security"]}} =
               api(pk, :put, "/v1/alert-rules", %{categories: ["security"]})

      assert {200, %{"data" => ["security"]}} =
               api(api_token_fixture(plat, ["read"]), :get, "/v1/alert-rules")
    end

    test "platform admins: list, add, setup link, sign out; needs the admin scope", %{
      ptok: k,
      plat: plat
    } do
      # Added in the portal only: a key that could add one would make its holder an admin.
      assert {404, _} =
               api(k, :post, "/v1/platform-admins", %{name: "Ops", email: "ops@x.test"})

      {:ok, %{id: id}} =
        Core.create_platform_admin(%{name: "Ops", email: "ops#{unique()}@x.test"}, @actor)

      assert {404, _} = api(k, :post, "/v1/platform-admins/#{id}/reset-2fa")

      assert {200, %{"data" => admins}} = api(k, :get, "/v1/platform-admins?limit=200")
      assert Enum.any?(admins, &(&1["id"] == id))
      refute Enum.any?(admins, &Map.has_key?(&1, "totp_secret"))
      assert {204, nil} = api(k, :post, "/v1/platform-admins/#{id}/setup-link")
      assert {204, nil} = api(k, :post, "/v1/platform-admins/#{id}/sign-out")
      assert {404, _} = api(k, :post, "/v1/platform-admins/#{Ecto.UUID.generate()}/sign-out")
      assert {403, _} = api(api_token_fixture(plat, ~w(read write)), :get, "/v1/platform-admins")
    end

    test "audit log pages by cursor; a tenant key sees only its own", %{
      ptok: k,
      tok: tk,
      t: t,
      scope: scope
    } do
      for n <- 1..3,
          do: {:ok, _} = Core.create_extension(scope, %{number: "#{200 + n}", name: "E"}, @actor)

      assert {200, %{"data" => [_, _], "next_cursor" => c}} =
               api(k, :get, "/v1/audit?limit=2&tenant_id=#{t.id}")

      assert {200, %{"data" => more}} =
               api(k, :get, "/v1/audit?limit=200&tenant_id=#{t.id}&cursor=#{c}")

      assert length(more) >= 2

      assert {200, %{"data" => mine}} = api(tk, :get, "/v1/audit?limit=200")
      assert Enum.all?(mine, &(&1["tenant_id"] == t.id))
    end

    test "API keys through the API: listed and revoked, never made by a key", %{
      tok: tk,
      scope: scope
    } do
      assert {404, _} = api(tk, :post, "/v1/api-keys", %{name: "CI", scopes: ["read"]})
      {%{id: id}, token} = api_key_fixture(scope, ["read"])

      assert {200, _} = api(token, :get, "/v1/me")
      assert {200, %{"data" => keys}} = api(tk, :get, "/v1/api-keys")
      refute inspect(keys) =~ token
      assert {204, nil} = api(tk, :delete, "/v1/api-keys/#{id}")
      assert {401, _} = api(token, :get, "/v1/me")
      assert {403, _} = api(api_token_fixture(scope, ~w(read write)), :get, "/v1/api-keys")
    end
  end

  describe "tenant" do
    test "extensions: create, change, delete; devices with a password shown once", %{tok: k} do
      assert {201, %{"data" => %{"id" => id}}} =
               api(k, :post, "/v1/extensions", %{number: "101", name: "Dana"})

      assert {200, %{"data" => %{"dnd" => true, "forward_busy" => "+97221234567"}}} =
               api(k, :patch, "/v1/extensions/#{id}", %{dnd: true, forward_busy: "+97221234567"})

      assert {201, %{"data" => %{"id" => did, "sip_username" => "101"}, "sip_password" => pw}} =
               api(k, :post, "/v1/extensions/#{id}/devices", %{label: "", kind: "softphone"})

      assert byte_size(pw) >= 16
      assert {200, %{"data" => %{"devices" => [dev]}}} = api(k, :get, "/v1/extensions/#{id}")
      refute inspect(dev) =~ pw
      assert {200, %{"sip_password" => pw2}} = api(k, :post, "/v1/devices/#{did}/reset-password")
      assert pw2 != pw

      # Provision now: only a device with a MAC, and only a registered one can be told.
      assert {422, %{"error" => %{"code" => "not_provisioned"}}} =
               api(k, :post, "/v1/devices/#{did}/provision")

      assert {201, %{"data" => %{"id" => desk}}} =
               api(k, :post, "/v1/extensions/#{id}/devices", %{
                 label: "desk",
                 kind: "desk_phone",
                 mac: "00:0B:82:12:34:57"
               })

      assert {409, %{"error" => %{"code" => "not_registered"}}} =
               api(k, :post, "/v1/devices/#{desk}/provision")

      assert {200,
              %{
                "data" => %{
                  "keys" => [%{"position" => 2, "extension" => "101"}],
                  "keys_managed" => true
                }
              }} =
               api(k, :put, "/v1/devices/#{desk}/keys", %{
                 keys: [%{position: 2, extension: "101"}]
               })

      assert {422, _} =
               api(k, :put, "/v1/devices/#{desk}/keys", %{
                 keys: [%{position: 17, extension: "101"}]
               })

      # A mobile app's UnifiedPush address: saved (never returned), refused when it is not one.
      b = &Base.url_encode64(&1, padding: false)
      p256dh = b.(<<4>> <> :crypto.strong_rand_bytes(64))

      address =
        Jason.encode!(%{
          endpoint: "https://ntfy.sh/up1",
          keys: %{p256dh: p256dh, auth: b.(:crypto.strong_rand_bytes(16))}
        })

      assert {200, %{"data" => %{"push_platform" => "unifiedpush"} = dev}} =
               api(k, :put, "/v1/devices/#{did}/push", %{address: address})

      refute inspect(dev) =~ p256dh
      assert {422, _} = api(k, :put, "/v1/devices/#{did}/push", %{address: "https://ntfy.sh/up1"})
      assert {400, _} = api(k, :put, "/v1/devices/#{did}/push", %{})

      assert {200, %{"data" => %{"push_platform" => nil}}} =
               api(k, :delete, "/v1/devices/#{did}/push")

      assert {200, %{"data" => %{"kind" => "softphone"}}} =
               api(k, :patch, "/v1/devices/#{did}", %{kind: "softphone"})

      assert {422, %{"error" => %{"code" => "fixed_kind"}}} =
               api(k, :patch, "/v1/devices/#{did}", %{kind: "ata"})

      assert {400, _} = api(k, :patch, "/v1/devices/#{did}", %{})

      assert {404, _} = api(k, :post, "/v1/devices/#{Ecto.UUID.generate()}/provision")
      assert {204, nil} = api(k, :delete, "/v1/devices/#{desk}")
      assert {204, nil} = api(k, :delete, "/v1/devices/#{did}")
      assert {204, nil} = api(k, :delete, "/v1/extensions/#{id}")
      assert {200, %{"data" => []}} = api(k, :get, "/v1/extensions")
    end

    test "voicemail: mailbox, greetings, messages, short-lived audio link", %{
      tok: k,
      scope: scope,
      t: t
    } do
      {:ok, ext} = Core.create_extension(scope, %{number: "101", name: "Dana"}, @actor)

      assert {200, %{"data" => %{"enabled" => true}}} =
               api(k, :get, "/v1/extensions/#{ext.id}/mailbox")

      assert {200, %{"data" => mb}} =
               api(k, :put, "/v1/extensions/#{ext.id}/mailbox", %{pin: "4831", email: "d@x.test"})

      refute Map.has_key?(mb, "pin_hash")

      assert {204, nil} =
               api(
                 k,
                 :put,
                 "/v1/extensions/#{ext.id}/greetings/unavailable",
                 {:raw, "audio/mpeg", @mp3}
               )

      assert {422, %{"error" => %{"code" => "not_audio"}}} =
               api(
                 k,
                 :put,
                 "/v1/extensions/#{ext.id}/greetings/unavailable",
                 {:raw, "audio/mpeg", "text"}
               )

      assert {200, %{"data" => ["unavailable"]}} =
               api(k, :get, "/v1/extensions/#{ext.id}/greetings")

      assert {204, nil} = api(k, :delete, "/v1/extensions/#{ext.id}/greetings/unavailable")

      mb = Telephony.mailbox(scope, ext.id)

      {:ok, msg} =
        Telephony.Voicemail.store_system(mb, @mp3, %{
          caller_number: "+97250",
          caller_name: "X",
          duration: 3,
          format: "mp3"
        })

      assert {200, %{"data" => [%{"id" => id, "extension_id" => eid, "folder" => "new"} = m]}} =
               api(k, :get, "/v1/voicemails?extension_id=#{ext.id}")

      assert id == msg.id and eid == ext.id
      refute Map.has_key?(m, "file_key")

      assert {200, %{"url" => url}} = api(k, :post, "/v1/voicemails/#{id}/audio-link")
      path = URI.parse(url).path
      audio = get(build_conn(), path)
      assert audio.status == 200 and audio.resp_body == @mp3
      assert get(build_conn(), path <> "x").status == 404

      assert {204, nil} = api(k, :post, "/v1/voicemails/#{id}/save")
      assert {200, %{"data" => [%{"folder" => "saved"}]}} = api(k, :get, "/v1/voicemails")
      assert {204, nil} = api(k, :delete, "/v1/voicemails/#{id}")
      assert {404, _} = api(k, :delete, "/v1/voicemails/#{id}")
      assert {204, nil} = api(k, :delete, "/v1/extensions/#{ext.id}/mailbox")
      _ = t
    end

    test "users: invite, role, extension, setup link, sign out, remove", %{tok: k, scope: scope} do
      {:ok, ext} = Core.create_extension(scope, %{number: "101", name: "Dana"}, @actor)

      assert {201, %{"data" => %{"id" => id, "role" => "tenant_user", "extension_id" => eid}}} =
               api(k, :post, "/v1/users", %{
                 name: "Dana",
                 email: "dana#{unique()}@x.test",
                 extension_id: ext.id
               })

      assert eid == ext.id

      assert {200, %{"data" => %{"role" => "tenant_user", "extension_id" => nil}}} =
               api(k, :patch, "/v1/users/#{id}", %{extension_id: nil})

      # A key never makes an admin (its holder would be one, past 2FA).
      assert {400, _} = api(k, :patch, "/v1/users/#{id}", %{role: "tenant_admin"})

      assert {400, _} =
               api(k, :post, "/v1/users", %{name: "A", email: "a@x.test", role: "tenant_admin"})

      assert {422, %{"error" => %{"code" => "unknown_role"}}} =
               api(k, :patch, "/v1/users/#{id}", %{role: "root"})

      assert {422, %{"error" => %{"code" => "no_such_extension"}}} =
               api(k, :patch, "/v1/users/#{id}", %{extension_id: Ecto.UUID.generate()})

      assert {204, nil} = api(k, :post, "/v1/users/#{id}/setup-link")
      assert {204, nil} = api(k, :post, "/v1/users/#{id}/sign-out")
      assert {200, %{"data" => [_, _]}} = api(k, :get, "/v1/users")
      assert {204, nil} = api(k, :delete, "/v1/users/#{id}")
    end

    test "routes: create, get, list, change, delete", %{tok: k} do
      {:ok, trunk} =
        Core.create_trunk(
          %Core.Scope{kind: :platform},
          %{name: "T", auth_mode: "ip", addresses: [%{host: "203.0.113.7"}]},
          @actor
        )

      body = %{name: "IL", prefixes: ["+972"], destination_class: "local", trunk_ids: [trunk.id]}

      assert {201, %{"data" => %{"id" => id, "trunk_ids" => [tid]}}} =
               api(k, :post, "/v1/routes", body)

      assert tid == trunk.id
      assert {200, %{"data" => %{"name" => "IL"}}} = api(k, :get, "/v1/routes/#{id}")

      assert {200, %{"data" => %{"strip_digits" => 1}}} =
               api(k, :patch, "/v1/routes/#{id}", %{strip_digits: 1})

      assert {200, %{"data" => [_]}} = api(k, :get, "/v1/routes")
      assert {204, nil} = api(k, :delete, "/v1/routes/#{id}")
    end

    test "users: no key clears someone's 2FA", %{tok: k} do
      {201, %{"data" => %{"id" => id}}} =
        api(k, :post, "/v1/users", %{
          email: "lost#{unique()}@x.test",
          name: "Lost",
          role: "tenant_user"
        })

      user = Core.get_user(id)
      secret = Core.new_totp_secret()
      {:ok, _} = Core.enable_totp(user, secret, totp_code(secret))
      # Cleared in the portal only.
      assert {404, _} = api(k, :post, "/v1/users/#{id}/reset-2fa")
      assert Core.totp_enabled?(Core.get_user(id))
    end

    test "recordings: rules set and read, an empty list, a live call to record not found", %{
      tok: k
    } do
      assert {200, %{"data" => %{"tenant" => "never"}}} = api(k, :get, "/v1/recording-rules")

      assert {200, %{"data" => %{"tenant" => "on_demand"}}} =
               api(k, :put, "/v1/recording-rules", %{target_type: "tenant", mode: "on_demand"})

      assert {422, _} =
               api(k, :put, "/v1/recording-rules", %{target_type: "tenant", mode: "sometimes"})

      assert {200, %{"data" => []}} = api(k, :get, "/v1/recordings")
      assert {404, _} = api(k, :get, "/v1/recordings/#{Ecto.UUID.generate()}/audio")

      assert {200, %{"data" => []}} =
               api(k, :get, "/v1/recordings?after=2026-12-01&number=050&direction=inbound")

      assert {400, _} = api(k, :get, "/v1/recordings?direction=sideways")

      assert {200, %{"data" => %{"days" => nil, "max" => nil, "in_force" => nil}}} =
               api(k, :get, "/v1/recording-retention")

      assert {200, %{"data" => %{"days" => 60, "in_force" => 60}}} =
               api(k, :put, "/v1/recording-retention", %{days: 60})

      assert {422, _} = api(k, :put, "/v1/recording-retention", %{days: 0})

      assert {200, %{"data" => %{"days" => 60, "min_days" => 7}}} =
               api(k, :put, "/v1/recording-retention", %{min_days: 7})

      assert {200, %{"data" => %{"used_bytes" => 0, "over_bytes" => 0}}} =
               api(k, :get, "/v1/recording-storage")

      # Starting and stopping takes the "calls" scope, which this key lacks.
      assert {403, _} =
               api(k, :post, "/v1/calls/#{Ecto.UUID.generate()}/recording", %{action: "start"})
    end

    test "call parking: settings, the parked calls", %{tok: k} do
      assert {200, %{"data" => %{"number" => "70", "slots" => 8}}} = api(k, :get, "/v1/parking")

      assert {200, %{"data" => %{"timeout_seconds" => 30}}} =
               api(k, :patch, "/v1/parking", %{timeout_seconds: 30})

      assert {422, _} = api(k, :patch, "/v1/parking", %{number: "72"})
      assert {200, %{"data" => []}} = api(k, :get, "/v1/parking/calls")
    end

    test "call settings: the defaults, one changed, limits", %{tok: k} do
      assert {200, %{"data" => %{"voicemail_max_seconds" => 180, "ivr_digit_seconds" => 2}}} =
               api(k, :get, "/v1/call-settings")

      assert {200, %{"data" => %{"voicemail_max_seconds" => 60, "ivr_digit_seconds" => 2}}} =
               api(k, :patch, "/v1/call-settings", %{voicemail_max_seconds: 60})

      assert {422, _} = api(k, :patch, "/v1/call-settings", %{voicemail_max_seconds: 601})
      assert {422, _} = api(k, :patch, "/v1/call-settings", %{wakeup_tries: nil})
    end

    test "feature codes: read, change, a clash refused", %{tok: k} do
      assert {200, %{"data" => %{"dnd_on" => "*78"}}} = api(k, :get, "/v1/feature-codes")

      assert {200, %{"data" => %{"dnd_on" => "*21"}}} =
               api(k, :put, "/v1/feature-codes", %{dnd_on: "*21"})

      assert {400, _} = api(k, :put, "/v1/feature-codes", %{dnd_off: "*2"})
    end

    test "ring groups: members in order, change, delete", %{tok: k} do
      {201, %{"data" => %{"id" => ext}}} =
        api(k, :post, "/v1/extensions", %{number: "101", name: "Dana"})

      body = %{
        name: "Sales",
        number: "600",
        strategy: "sequential",
        members: [
          %{type: "external", number: "+972501234567"},
          %{type: "extension", extension_id: ext}
        ],
        no_answer_type: "voicemail",
        no_answer_id: ext
      }

      assert {201, %{"data" => %{"id" => id, "members" => [%{"number" => "+972501234567"}, _]}}} =
               api(k, :post, "/v1/ring-groups", body)

      assert {200, %{"data" => %{"strategy" => "all", "members" => [%{"extension_id" => ^ext}]}}} =
               api(k, :patch, "/v1/ring-groups/#{id}", %{
                 strategy: "all",
                 members: [%{type: "extension", extension_id: ext}]
               })

      assert {422, _} = api(k, :post, "/v1/ring-groups", %{name: "Clash", number: "101"})
      assert {200, %{"data" => [_]}} = api(k, :get, "/v1/ring-groups")
      assert {204, nil} = api(k, :delete, "/v1/ring-groups/#{id}")
    end

    test "queues: agents in order, change, delete", %{tok: k} do
      {201, %{"data" => %{"id" => ext}}} =
        api(k, :post, "/v1/extensions", %{number: "101", name: "Dana"})

      body = %{
        name: "Support",
        number: "600",
        strategy: "round_robin",
        members: [%{extension_id: ext}],
        overflow_type: "voicemail",
        overflow_id: ext
      }

      assert {201, %{"data" => %{"id" => id, "members" => [%{"extension_id" => ^ext}]}}} =
               api(k, :post, "/v1/queues", body)

      assert {200, %{"data" => %{"strategy" => "ring_all", "max_wait_seconds" => nil}}} =
               api(k, :patch, "/v1/queues/#{id}", %{strategy: "ring_all", max_wait_seconds: nil})

      assert {200, %{"data" => [%{"id" => ^ext, "status" => "available", "since" => nil}]}} =
               api(k, :get, "/v1/agents")

      assert {200, %{"data" => %{"status" => "paused", "reason" => "lunch"}}} =
               api(k, :patch, "/v1/agents/#{ext}", %{status: "paused", reason: "lunch"})

      assert {422, _} = api(k, :patch, "/v1/agents/#{ext}", %{status: "asleep"})
      assert {422, _} = api(k, :patch, "/v1/agents/#{ext}", %{})
      assert {404, _} = api(k, :patch, "/v1/agents/nope", %{status: "available"})
      assert {404, _} = api(k, :get, "/v1/agents/#{Ecto.UUID.generate()}")

      assert {200, %{"data" => %{"number" => "101", "queues" => [%{"name" => "Support"}]}}} =
               api(k, :get, "/v1/agents/#{ext}")

      assert {422, _} = api(k, :post, "/v1/queues", %{name: "Clash", number: "101"})
      assert {200, %{"data" => [_]}} = api(k, :get, "/v1/queues")
      assert {204, nil} = api(k, :delete, "/v1/queues/#{id}")
    end

    test "conference rooms: PINs set but never returned, change, live control, delete", %{
      tok: k,
      scope: scope
    } do
      calls = api_token_fixture(scope, ~w(calls))
      body = %{name: "Board", number: "700", pin: "4826", moderator_pin: "9371"}

      assert {201,
              %{"data" => %{"id" => id, "pin_set" => true, "moderator_pin_set" => true} = room}} =
               api(k, :post, "/v1/conferences", body)

      refute Map.has_key?(room, "pin_hash") or Map.has_key?(room, "pin")

      assert {200, %{"data" => %{"pin_set" => false, "moderator_pin_set" => true}}} =
               api(k, :patch, "/v1/conferences/#{id}", %{remove_pin: true})

      assert {422, _} = api(k, :post, "/v1/conferences", %{name: "Weak", pin: "0000"})
      assert {200, %{"data" => [_]}} = api(k, :get, "/v1/conferences")

      # Live control: nobody in the room yet.
      assert {403, _} = api(k, :get, "/v1/conferences/#{id}/live")

      assert {200, %{"data" => %{"live" => false, "members" => []}}} =
               api(calls, :get, "/v1/conferences/#{id}/live")

      assert {422, %{"error" => %{"code" => "not_live"}}} =
               api(calls, :post, "/v1/conferences/#{id}/actions", %{action: "kick", member_id: 3})

      assert {422, %{"error" => %{"code" => "bad_action"}}} =
               api(calls, :post, "/v1/conferences/#{id}/actions", %{action: "explode"})

      assert {400, _} = api(calls, :post, "/v1/conferences/#{id}/actions", %{})
      assert {204, nil} = api(k, :delete, "/v1/conferences/#{id}")
      # A room not the tenant's: 404 (raised here; ErrorJSON renders it in a real request).
      assert_raise Ecto.NoResultsError, fn -> api(calls, :get, "/v1/conferences/#{id}/live") end
    end

    test "announcements: a recording, then a menu; a number points at it; change, delete", %{
      tok: k
    } do
      {201, %{"data" => %{"id" => menu}}} = api(k, :post, "/v1/ivrs", %{name: "Main"})
      body = %{name: "Moved", prompt_id: Ecto.UUID.generate(), next_type: "ivr", next_id: menu}

      assert {201, %{"data" => %{"id" => id, "next_type" => "ivr", "skippable" => false}}} =
               api(k, :post, "/v1/announcements", body)

      assert {422, %{"error" => %{"details" => %{"prompt_id" => _}}}} =
               api(k, :post, "/v1/announcements", %{name: "No recording"})

      assert {200, %{"data" => %{"skippable" => true, "next_type" => "hangup"}}} =
               api(k, :patch, "/v1/announcements/#{id}", %{skippable: true, next_type: "hangup"})

      assert {200, %{"data" => [%{"name" => "Moved"}]}} = api(k, :get, "/v1/announcements")
      assert {204, nil} = api(k, :delete, "/v1/announcements/#{id}")
    end

    test "AI voice agents: the password never returned, an inside address refused", %{tok: k} do
      # Addresses, so nothing is looked up; an address needs no TLS certificate.
      body = %{name: "Nora", sip_user: "a", host: "8.8.8.8", transport: "udp"}
      login = %{username: "u", password: "s3cret"}

      assert {201, %{"data" => %{"id" => id, "password_set" => true, "srtp" => true} = data}} =
               api(k, :post, "/v1/voice-agents", Map.merge(body, login))

      refute Map.has_key?(data, "password")

      assert {422, %{"error" => %{"details" => %{"host" => _}}}} =
               api(k, :patch, "/v1/voice-agents/#{id}", %{host: "169.254.169.254"})

      assert {200, %{"data" => %{"fallback_type" => "hangup", "password_set" => true}}} =
               api(k, :patch, "/v1/voice-agents/#{id}", %{fallback_type: "hangup", password: ""})

      assert {200, %{"data" => [%{"name" => "Nora"}]}} = api(k, :get, "/v1/voice-agents")
      assert {204, nil} = api(k, :delete, "/v1/voice-agents/#{id}")
    end

    test "contacts: numbers and a speed dial; a speed dial taken; change, delete", %{tok: k} do
      body = %{name: "Dana", numbers: ["+972501234567"], speed_dial: "55"}

      assert {201, %{"data" => %{"id" => id, "numbers" => ["+972501234567"]}}} =
               api(k, :post, "/v1/contacts", body)

      assert {422, %{"error" => %{"details" => %{"speed_dial" => _}}}} =
               api(k, :post, "/v1/contacts", %{name: "Other", speed_dial: "55"})

      assert {200, %{"data" => %{"company" => "Acme"}}} =
               api(k, :patch, "/v1/contacts/#{id}", %{company: "Acme"})

      assert {200, %{"data" => [%{"name" => "Dana"}]}} = api(k, :get, "/v1/contacts")
      assert {204, nil} = api(k, :delete, "/v1/contacts/#{id}")
    end

    test "locations: an address, one default, a device's and an extension's (#58)", %{tok: k} do
      body = %{
        name: "HQ",
        country: "il",
        city: "Haifa",
        networks: ["198.51.100.0/24"],
        is_default: true
      }

      assert {201, %{"data" => %{"id" => id, "country" => "IL", "is_default" => true}}} =
               api(k, :post, "/v1/locations", body)

      assert {422, %{"error" => %{"details" => %{"country" => _}}}} =
               api(k, :post, "/v1/locations", %{name: "X", country: "Israel"})

      assert {200, %{"data" => %{"floor" => "3"}}} =
               api(k, :patch, "/v1/locations/#{id}", %{floor: "3"})

      {201, %{"data" => %{"id" => ext}}} =
        api(k, :post, "/v1/extensions", %{number: "150", name: "L"})

      assert {200, %{"data" => %{"location_id" => ^id}}} =
               api(k, :patch, "/v1/extensions/#{ext}", %{location_id: id})

      {201, %{"data" => %{"id" => dev}}} =
        api(k, :post, "/v1/extensions/#{ext}/devices", %{label: "x", kind: "softphone"})

      assert {200, %{"data" => %{"location_id" => ^id}}} =
               api(k, :patch, "/v1/devices/#{dev}", %{location_id: id})

      assert {200, %{"data" => %{"location_id" => nil}}} =
               api(k, :patch, "/v1/devices/#{dev}", %{location_id: nil})

      assert {200, %{"data" => [%{"name" => "HQ"}]}} = api(k, :get, "/v1/locations")
      assert {204, nil} = api(k, :delete, "/v1/locations/#{id}")
    end

    test "numbers' addresses for emergency calls (#62): the company's own; the platform's all",
         %{tok: k, ptok: pk, plat: plat, t: t} do
      {:ok, trunk} =
        Core.create_trunk(
          plat,
          %{name: "C", auth_mode: "ip", addresses: [%{host: "192.0.2.70"}]},
          @actor
        )

      {:ok, did} =
        Core.create_did(
          plat,
          %{number: "+97248000009", trunk_id: trunk.id, tenant_id: t.id},
          @actor
        )

      assert {200,
              %{"data" => [%{"number" => "+97248000009", "source" => nil, "location" => nil}]}} =
               api(k, :get, "/v1/numbers/locations")

      {201, %{"data" => %{"id" => lid}}} =
        api(k, :post, "/v1/locations", %{name: "HQ", country: "IL", is_default: true})

      assert {200, %{"data" => %{"source" => "default", "location" => %{"id" => ^lid}}}} =
               api(k, :get, "/v1/numbers/#{did.id}/location")

      assert {200, %{"data" => [%{"tenant_id" => tid, "location" => %{"name" => "HQ"}}]}} =
               api(pk, :get, "/v1/numbers/locations")

      assert tid == t.id
      assert {404, _} = api(k, :get, "/v1/numbers/#{Ecto.UUID.generate()}/location")
    end

    test "IVR menus: options, a nested menu, change, delete", %{tok: k} do
      {201, %{"data" => %{"id" => sub}}} = api(k, :post, "/v1/ivrs", %{name: "Sales"})

      body = %{
        name: "Main",
        system_prompt: "ivr/ivr-thank_you_for_calling.wav",
        options: [%{key: "1", type: "ivr", id: sub}, %{key: "0", type: "hangup"}]
      }

      assert {201, %{"data" => %{"id" => id, "options" => [%{"key" => "1"}, %{"key" => "0"}]}}} =
               api(k, :post, "/v1/ivrs", body)

      assert {200, %{"data" => %{"direct_dial" => true, "options" => []}}} =
               api(k, :patch, "/v1/ivrs/#{id}", %{direct_dial: true, options: []})

      assert {422, _} =
               api(k, :post, "/v1/ivrs", %{
                 name: "X",
                 options: [%{key: "1", type: "hangup"}, %{key: "1", type: "hangup"}]
               })

      assert {200, %{"data" => %{"connect_with" => "music"}}} =
               api(k, :patch, "/v1/ivrs/#{id}", %{
                 connect_with: "music",
                 invalid_system_prompt: "ivr/ivr-im_sorry.wav"
               })

      assert {204, nil} = api(k, :put, "/v1/prompts/hold-music", %{prompt_id: nil})
      assert {404, _} = api(k, :put, "/v1/prompts/hold-music", %{prompt_id: Ecto.UUID.generate()})
      assert {400, _} = api(k, :put, "/v1/prompts/hold-music", %{prompt_id: 5})
      assert {200, %{"data" => [_, _]}} = api(k, :get, "/v1/ivrs")
      assert {204, nil} = api(k, :delete, "/v1/ivrs/#{id}")
    end

    test "time conditions and holidays: rules, override, delete", %{tok: k} do
      body = %{
        name: "Office",
        code: 3,
        rules: [%{days: [7, 1, 2, 3, 4], from: "09:00", to: "17:00"}],
        closed_type: "hangup"
      }

      assert {201, %{"data" => %{"id" => id, "rules" => [%{"days" => [7, 1, 2, 3, 4]}]}}} =
               api(k, :post, "/v1/time-conditions", body)

      assert {200, %{"data" => %{"override" => "closed"}}} =
               api(k, :post, "/v1/time-conditions/#{id}/override", %{override: "closed"})

      assert {200, %{"data" => %{"override" => nil}}} =
               api(k, :post, "/v1/time-conditions/#{id}/override", %{override: nil})

      assert {400, _} = api(k, :post, "/v1/time-conditions/#{id}/override", %{override: "maybe"})

      assert {201, %{"data" => %{"id" => hid, "ends_on" => "2026-12-25"}}} =
               api(k, :post, "/v1/holidays", %{name: "Office party", starts_on: "2026-12-25"})

      assert {200, %{"data" => [_]}} = api(k, :get, "/v1/holidays")
      assert {204, nil} = api(k, :delete, "/v1/holidays/#{hid}")
      assert {204, nil} = api(k, :delete, "/v1/time-conditions/#{id}")
    end

    test "office IPs: add, list, remove; another tenant's is not found", %{tok: k} do
      assert {201, %{"data" => %{"id" => id, "scope" => "sip", "kind" => "allow"}}} =
               api(k, :post, "/v1/office-ips", %{
                 cidr: "198.51.100.20",
                 reason: "HQ",
                 kind: "block"
               })

      assert {200, %{"data" => [_]}} = api(k, :get, "/v1/office-ips")
      other = api_token_fixture(Core.scope_for(user_fixture(tenant_fixture())), ~w(read write))
      assert {404, _} = api(other, :delete, "/v1/office-ips/#{id}")
      assert {204, nil} = api(k, :delete, "/v1/office-ips/#{id}")
      _ = QPBX.Firewall.sync_status()
    end

    test "webhooks: add (secret once), change, rotate, deliveries, resend, remove", %{
      tok: k,
      t: t,
      scope: scope
    } do
      old = Application.get_env(:qpbx, QPBX.Integrations)
      Application.put_env(:qpbx, QPBX.Integrations, [])
      on_exit(fn -> Application.put_env(:qpbx, QPBX.Integrations, old || []) end)

      assert {422, %{"error" => %{"details" => %{"url" => ["must start with https://"]}}}} =
               api(k, :post, "/v1/webhooks", %{
                 url: "http://1.1.1.1/",
                 event_types: ["call.started"]
               })

      assert {422, %{"error" => %{"details" => %{"url" => ["points to an internal address"]}}}} =
               api(k, :post, "/v1/webhooks", %{
                 url: "https://[::ffff:127.0.0.1]/",
                 event_types: ["call.started"]
               })

      assert {201, %{"data" => %{"id" => id} = w, "secret" => "whsec_" <> _ = secret}} =
               api(k, :post, "/v1/webhooks", %{
                 url: "https://1.1.1.1/hook",
                 event_types: ["call.started"]
               })

      refute inspect(w) =~ secret
      assert {200, %{"data" => [_]}} = api(k, :get, "/v1/webhooks")

      assert {200, %{"data" => %{"enabled" => false}}} =
               api(k, :patch, "/v1/webhooks/#{id}", %{enabled: false})

      assert {200, %{"secret" => new}} = api(k, :post, "/v1/webhooks/#{id}/rotate-secret")
      assert new != secret

      {:ok, _} =
        QPBX.Integrations.update_webhook(
          scope,
          QPBX.Integrations.get_webhook(scope, id),
          %{enabled: true},
          {:system, "t"}
        )

      :ok =
        QPBX.Integrations.Webhooks.dispatch(%QPBX.Events.CallEvent{
          type: "started",
          tenant_id: t.id,
          call_id: "c1",
          at: DateTime.utc_now()
        })

      assert {200,
              %{"data" => [%{"id" => did, "status" => "pending", "event_type" => "call.started"}]}} =
               api(k, :get, "/v1/webhooks/#{id}/deliveries")

      assert {200, %{"data" => %{"payload" => payload}}} =
               api(k, :get, "/v1/webhook-deliveries/#{did}")

      assert %{"type" => "call.started", "data" => %{"call_id" => "c1"}} = Jason.decode!(payload)

      assert {201, %{"data" => %{"event_type" => "call.started"}}} =
               api(k, :post, "/v1/webhook-deliveries/#{did}/resend")

      other =
        api_token_fixture(Core.scope_for(user_fixture(tenant_fixture())), ~w(read write admin))

      assert {404, _} = api(other, :get, "/v1/webhooks/#{id}")
      assert {404, _} = api(other, :post, "/v1/webhook-deliveries/#{did}/resend")
      assert {403, _} = api(api_token_fixture(scope, ~w(read write)), :get, "/v1/webhooks")
      assert {204, nil} = api(k, :delete, "/v1/webhooks/#{id}")
    end

    test "live calls: click-to-call checks before anything rings; list, hang up and transfer need a live call",
         %{tok: k, scope: scope} do
      {:ok, ext} = Core.create_extension(scope, %{number: "101", name: "Dana"}, @actor)
      calls = api_token_fixture(scope, ["calls"])

      assert {403, %{"error" => %{"code" => "missing_scope"}}} =
               api(k, :post, "/v1/calls", %{extension_id: ext.id, to: "102"})

      assert {400, _} = api(calls, :post, "/v1/calls", %{to: "102"})

      assert {422, %{"error" => %{"code" => "bad_target"}}} =
               api(calls, :post, "/v1/calls", %{extension_id: ext.id, to: "102; reload"})

      assert {422, %{"error" => %{"code" => "no_devices"}}} =
               api(calls, :post, "/v1/calls", %{extension_id: ext.id, to: "102"})

      assert {404, _} =
               api(calls, :post, "/v1/calls", %{extension_id: Ecto.UUID.generate(), to: "102"})

      # Listen (#51): a company admin's (admin scope); the same checks; a mode or a number that is
      # not one.
      body = %{extension_id: ext.id, extension: "102", mode: "listen"}

      assert {403, %{"error" => %{"code" => "missing_scope"}}} =
               api(calls, :post, "/v1/calls/listen", body)

      admin = api_token_fixture(scope, ["admin"])

      assert {422, %{"error" => %{"code" => "no_devices"}}} =
               api(admin, :post, "/v1/calls/listen", body)

      assert {422, %{"error" => %{"code" => "bad_target"}}} =
               api(admin, :post, "/v1/calls/listen", %{body | mode: "spy"})

      assert {400, _} = api(admin, :post, "/v1/calls/listen", %{extension_id: ext.id})

      assert {200, %{"data" => []}} = api(calls, :get, "/v1/calls/live")
      assert {404, _} = api(calls, :post, "/v1/calls/#{Ecto.UUID.generate()}/hangup")

      assert {404, _} =
               api(calls, :post, "/v1/calls/#{Ecto.UUID.generate()}/transfer", %{to: "103"})
    end

    test "Reach: a call asked for; only with the plan's feature, the company's own menu, number and recording",
         %{t: t, scope: scope} do
      k = api_token_fixture(scope, ~w(calls))
      {:ok, ivr} = Core.create_ivr(scope, %{name: "Reach menu"}, {:system, "test"})
      body = %{number: "0521234567", ivr_id: ivr.id, external_id: "order 7"}
      assert {422, %{"error" => %{"code" => "no_reach"}}} = api(k, :post, "/v1/reach/calls", body)

      {:ok, _} =
        Core.update_plan(
          Core.get_plan!(t.plan_id),
          %{features: %{"reach" => true}},
          {:system, "test"}
        )

      tk = api_token_fixture(scope, ~w(read write))

      assert {200, %{"data" => %{"rules" => [%{"from" => "09:00"}], "at_once" => 5}}} =
               api(tk, :get, "/v1/reach/settings")

      assert {200, %{"data" => %{"rules" => [], "at_once" => 2}}} =
               api(tk, :patch, "/v1/reach/settings", %{rules: [], at_once: 2})

      assert {422, _} = api(tk, :patch, "/v1/reach/settings", %{outside_hours: "maybe"})

      assert {202, %{"data" => %{"id" => id, "number" => "+972521234567", "status" => "waiting"}}} =
               api(k, :post, "/v1/reach/calls", body)

      QPBX.Telephony.Cache.clear()
      QPBX.Telephony.ReachPlacer.tick(DateTime.utc_now())
      assert_enqueued(worker: QPBX.Telephony.ReachDial, args: %{reach_id: id})

      assert {201, %{"data" => %{"id" => oid, "number" => "+972527777777", "source" => "api"}}} =
               api(tk, :post, "/v1/reach/opt-outs", %{number: "0527777777"})

      assert {202, %{"data" => %{"status" => "done", "outcome" => "opted_out"}}} =
               api(k, :post, "/v1/reach/calls", %{number: "0527777777", ivr_id: ivr.id})

      assert {200, %{"data" => [%{"id" => ^oid}]}} = api(tk, :get, "/v1/reach/opt-outs")

      assert {200, %{"data" => [%{"outcome" => "opted_out"}], "next_cursor" => next}} =
               api(tk, :get, "/v1/reach/calls?limit=1")

      assert {200, %{"data" => [%{"id" => ^id}], "next_cursor" => nil}} =
               api(tk, :get, "/v1/reach/calls?limit=1&cursor=#{next}")

      for {query, found} <- [
            {"external_id=order%207&number=123", 1},
            {"ivr_id=#{ivr.id}&status=waiting", 1},
            {"ivr_id=nope", 0},
            {"outcome=busy", 0},
            {"from=#{Date.add(Date.utc_today(), 2)}", 0}
          ] do
        assert {200, %{"data" => list}} = api(tk, :get, "/v1/reach/calls?" <> query)
        assert length(list) == found
      end

      assert {200, %{"data" => %{"tried_at" => [_]}}} = api(tk, :get, "/v1/reach/calls/#{id}")
      # Handed to be dialled a moment ago: too late.
      assert {422, %{"error" => %{"code" => "not_waiting"}}} =
               api(k, :post, "/v1/reach/calls/#{id}/cancel")

      another = %{number: "0521234568", ivr_id: ivr.id}
      assert {202, %{"data" => %{"id" => late}}} = api(k, :post, "/v1/reach/calls", another)

      assert {200, %{"data" => %{"outcome" => "cancelled"}}} =
               api(k, :post, "/v1/reach/calls/#{late}/cancel")

      assert {403, _} = api(tk, :post, "/v1/reach/calls/#{late}/cancel")
      stranger = api_token_fixture(Core.scope_for(user_fixture(tenant_fixture())), ~w(read calls))
      assert {200, %{"data" => []}} = api(stranger, :get, "/v1/reach/calls")
      assert {404, _} = api(stranger, :get, "/v1/reach/calls/#{id}")
      assert {404, _} = api(stranger, :post, "/v1/reach/calls/#{id}/cancel")

      assert {204, _} = api(tk, :delete, "/v1/reach/opt-outs/#{oid}")
      assert {404, _} = api(tk, :delete, "/v1/reach/opt-outs/#{oid}")

      other = Core.scope_for(user_fixture(tenant_fixture()))
      {:ok, theirs} = Core.create_ivr(other, %{name: "Theirs"}, {:system, "test"})

      for {bad, field} <- [
            {body, "external_id"},
            {%{body | external_id: nil, ivr_id: theirs.id}, "ivr_id"},
            {Map.put(body, :from_number, "+97239990000"), "from_number"},
            {Map.put(body, :prompt_id, Ecto.UUID.generate()), "prompt_id"},
            {%{body | number: "abc"}, "number"},
            {Map.put(body, :ring_seconds, 5), "ring_seconds"},
            {Map.merge(body, %{external_id: nil, time_zone: "Nowhere"}), "time_zone"}
          ] do
        assert {422, %{"error" => %{"details" => details}}} =
                 api(k, :post, "/v1/reach/calls", bad)

        assert Map.keys(details) == [field]
      end

      assert {403, _} = api(api_token_fixture(scope, ~w(read)), :post, "/v1/reach/calls", body)
    end

    test "wake-up calls: set, changed, listed, cancelled", %{tok: k, scope: scope} do
      {:ok, ext} = Core.create_extension(scope, %{number: "101", name: "Room"}, @actor)

      assert {200, %{"data" => %{"id" => id, "at" => "07:30:00", "daily" => false}}} =
               api(k, :post, "/v1/wakeups", %{extension_id: ext.id, at: "07:30"})

      assert {200, %{"data" => %{"id" => ^id, "daily" => true}}} =
               api(k, :post, "/v1/wakeups", %{extension_id: ext.id, at: "06:00", daily: true})

      assert {200, %{"data" => [%{"at" => "06:00:00"}]}} = api(k, :get, "/v1/wakeups")
      assert {422, _} = api(k, :post, "/v1/wakeups", %{extension_id: ext.id, at: "25:00"})

      assert {404, _} =
               api(k, :post, "/v1/wakeups", %{extension_id: Ecto.UUID.generate(), at: "07:00"})

      assert {400, _} = api(k, :post, "/v1/wakeups", %{at: "07:00"})
      assert {204, nil} = api(k, :delete, "/v1/wakeups/#{id}")
      assert {404, _} = api(k, :delete, "/v1/wakeups/#{id}")
    end

    test "calls: records by cursor, CSV export, daily usage", %{tok: k, t: t} do
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      for n <- 1..3 do
        uuid = Ecto.UUID.generate()

        QPBX.Repo.insert!(%Telephony.Cdr{
          tenant_id: t.id,
          leg_uuid: uuid,
          call_uuid: uuid,
          leg: "a",
          direction: "internal",
          caller_number: "101",
          destination: "10#{n}",
          started_at: DateTime.add(now, -n * 60),
          ended_at: DateTime.add(now, -n * 60 + 5),
          duration: 5,
          billsec: 3,
          disposition: "answered"
        })
      end

      assert {200, %{"data" => [%{"destination" => "101"}, _], "next_cursor" => c}} =
               api(k, :get, "/v1/calls?limit=2")

      assert {200, %{"data" => [%{"destination" => "103"}], "next_cursor" => nil}} =
               api(k, :get, "/v1/calls?limit=2&cursor=#{c}")

      assert {400, _} = api(k, :get, "/v1/calls?cursor=bad")

      csv =
        build_conn()
        |> put_req_header("authorization", "Bearer " <> k)
        |> get("/v1/calls/export?destination=x")

      assert csv.status == 200
      assert [_header, _, _, _] = String.split(csv.resp_body, "\r\n", trim: true)
      assert {200, %{"data" => _}} = api(k, :get, "/v1/usage/daily?days=7")
    end
  end

  describe "dial rules" do
    test "rules and groups through the API; the check says what would happen", %{tok: k, scope: s} do
      {:ok, ext} = Core.create_extension(s, %{number: "101", name: "A"}, @actor)

      assert {201, %{"data" => %{"id" => id, "pattern" => "+.", "action" => "block"}}} =
               api(k, :post, "/v1/dial-rules", %{pattern: "+.", action: "block"})

      assert {201, %{"data" => %{"id" => gid}}} =
               api(k, :post, "/v1/dial-groups", %{name: "Managers", extension_ids: [ext.id]})

      assert {201, _} =
               api(k, :post, "/v1/dial-rules", %{
                 pattern: "00.",
                 action: "allow",
                 target_type: "group",
                 target_id: gid,
                 name: "Abroad"
               })

      assert {422, %{"error" => %{"details" => %{"pattern" => [msg]}}}} =
               api(k, :post, "/v1/dial-rules", %{pattern: "52X", action: "block"})

      assert msg =~ "start with 0"
      assert {200, %{"data" => [_, _]}} = api(k, :get, "/v1/dial-rules")
      assert {200, %{"data" => [%{"extension_ids" => [_]}]}} = api(k, :get, "/v1/dial-groups")

      Telephony.Cache.clear()

      assert {200, %{"data" => %{"result" => "blocked", "level" => "tenant", "explanation" => e}}} =
               api(k, :post, "/v1/dial-rules/check", %{number: "031234567"})

      assert e =~ "blocked by the rule for everyone"

      assert {200,
              %{"data" => %{"result" => r, "rule" => %{"name" => "Abroad"}, "level" => "group"}}} =
               api(k, :post, "/v1/dial-rules/check", %{number: "00442012345678", extension: "101"})

      assert r in ["allowed", "no_route", "class_refused"]
      assert {400, _} = api(k, :post, "/v1/dial-rules/check", %{number: "1", extension: "999"})

      assert {200, %{"data" => %{"action" => "allow"}}} =
               api(k, :patch, "/v1/dial-rules/#{id}", %{action: "allow"})

      assert {204, nil} = api(k, :delete, "/v1/dial-rules/#{id}")
      assert {204, nil} = api(k, :delete, "/v1/dial-groups/#{gid}")
      assert {200, %{"data" => []}} = api(k, :get, "/v1/dial-rules")
    end
  end
end
