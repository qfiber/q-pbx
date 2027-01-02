defmodule QPBX.Web.TelephonyPagesTest do
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Migration.FreePBXSample

  @actor {:system, "test"}

  setup %{conn: conn} do
    tenant = tenant_fixture()
    admin = user_fixture(tenant, "tenant_admin")
    %{conn: conn, tenant: tenant, admin: admin, scope: Core.scope_for(admin)}
  end

  describe "tenant admin pages" do
    setup %{conn: conn, admin: admin}, do: %{conn: signed_in_conn(conn, admin)}

    test "a mobile app's UnifiedPush address: pasted, refused when it is not one, removed (#28)",
         %{conn: conn, scope: scope} do
      {:ok, ext} = Core.create_extension(scope, %{number: "152", name: "Mobile"}, @actor)
      {:ok, dev, _} = Core.add_device(scope, ext, %{label: "m", kind: "mobile"}, @actor)
      # Apps only: a softphone (Meow on a computer or a phone) too, never a desk phone.
      {:ok, soft, _} = Core.add_device(scope, ext, %{label: "s", kind: "softphone"}, @actor)
      {:ok, desk, _} = Core.add_device(scope, ext, %{label: "d", kind: "desk_phone"}, @actor)
      {:ok, view, _} = live(conn, ~p"/app/extensions/#{ext.id}")
      assert has_element?(view, "#push-#{soft.id}")
      # The kind changes in place among the apps and desk phones; the bell follows it.
      view |> form("#kind-#{desk.id}", %{device: desk.id, kind: "mobile"}) |> render_change()
      assert Core.get_device(scope, desk.id).kind == "mobile"
      assert has_element?(view, "#push-#{desk.id}")
      view |> form("#kind-#{desk.id}", %{device: desk.id, kind: "desk_phone"}) |> render_change()
      refute has_element?(view, "#push-#{desk.id}")
      refute has_element?(view, "input[name='extension[push_wake]']")

      view |> element("#push-#{dev.id}") |> render_click()
      assert has_element?(view, "#push-form #push-novadialer")

      assert view |> form("#push-form", %{push: "https://ntfy.sh/x"}) |> render_submit() =~
               "That is not a push address"

      b = &Base.url_encode64(&1, padding: false)

      address =
        Jason.encode!(%{
          endpoint: "https://ntfy.sh/up152",
          keys: %{
            p256dh: b.(<<4>> <> :crypto.strong_rand_bytes(64)),
            auth: b.(:crypto.strong_rand_bytes(16))
          }
        })

      view |> form("#push-form", %{push: address}) |> render_submit()
      assert Core.device_push?(Core.get_device(scope, dev.id))
      assert Core.get_extension!(scope, ext.id).push_wake
      {:ok, view, _} = live(conn, ~p"/app/extensions/#{ext.id}")
      assert has_element?(view, "input[name='extension[push_wake]'][checked]")

      view |> element("#push-#{dev.id}") |> render_click()
      assert has_element?(view, "#push-set")
      view |> element("#push-remove") |> render_click()
      refute Core.device_push?(Core.get_device(scope, dev.id))
    end

    test "a phone with a MAC: the guide with this server's address, then its status from its fetches",
         %{conn: conn, scope: scope} do
      {:ok, ext} = Core.create_extension(scope, %{number: "151", name: "Desk"}, @actor)

      {:ok, dev, _} =
        Core.add_device(scope, ext, %{label: "", kind: "desk_phone", mac: "000b82aa0151"}, @actor)

      {:ok, view, html} = live(conn, ~p"/app/extensions/#{ext.id}")
      host = String.replace(QPBX.Web.Endpoint.url(), ~r{\Ahttps?://}, "")
      assert html =~ ~s(id="prov-url">#{host}/prov</code>)
      assert html =~ "00:0B:82:AA:01:51"
      assert html =~ "Waiting for the phone"

      req = %{
        mac: "000b82aa0151",
        password: nil,
        ip: "198.51.100.9",
        user_agent: "GS",
        base_url: "https://x"
      }

      {:ok, _} = QPBX.Provisioning.fetch(req)
      {:ok, _view, html} = live(conn, ~p"/app/extensions/#{ext.id}")
      assert html =~ "Set up" and html =~ "198.51.100.9"

      {:ok, _} = QPBX.Provisioning.fetch(%{req | password: QPBX.Repo.reload!(dev).prov_secret})

      {:error, :unauthorized} =
        QPBX.Provisioning.fetch(%{req | password: "nope", ip: "203.0.113.5"})

      html = render(view) && elem(live(conn, ~p"/app/extensions/#{ext.id}"), 2)
      assert html =~ "Refused" and html =~ "a wrong password"

      # Provision now: in the tests no Kamailio answers, so the phone counts as not registered.
      {:ok, view, _} = live(conn, ~p"/app/extensions/#{ext.id}")
      view |> element("#provision-#{dev.id}") |> render_click()
      assert render(view) =~ "is not registered"

      # Its keys: key 2 a busy lamp on this extension.
      view |> element("#keys-#{dev.id}") |> render_click()
      assert has_element?(view, "#keys-form")

      view
      |> form("#keys-form",
        keys: %{
          "2" => %{"extension" => "151", "label" => "Desk"},
          "3" => %{"extension" => "*45151", "label" => "Queues"}
        }
      )
      |> render_submit()

      assert render(view) =~ "Keys saved"

      # Key 3 the phone's own queue login (a lamp of its own).
      assert [
               %{position: 2, extension: "151", label: "Desk"},
               %{position: 3, extension: "*45151"}
             ] =
               Core.get_device(scope, dev.id).keys
    end

    test "an extension's devices say whether each is online, a fax-only ATA too (#54)",
         %{conn: conn, scope: scope, tenant: t} do
      {:ok, box} = Core.create_fax_box(scope, %{name: "Fax"}, @actor)

      {:ok, ext} =
        Core.create_extension(
          scope,
          %{number: "160", name: "Fax", call_type: "fax", fax_box_id: box.id},
          @actor
        )

      {:ok, ata, _} = Core.add_device(scope, ext, %{label: "fax", kind: "ata"}, @actor)
      {:ok, desk, _} = Core.add_device(scope, ext, %{label: "desk", kind: "desk_phone"}, @actor)
      old = Application.get_env(:qpbx, QPBX.Edge)

      Application.put_env(:qpbx, QPBX.Edge,
        jsonrpc_url: "http://kamailio.test/RPC",
        req_options: [plug: {Req.Test, __MODULE__}]
      )

      on_exit(fn -> Application.put_env(:qpbx, QPBX.Edge, old || []) end)
      aor = %{"AoR" => "160-fax@#{t.sip_domain}"}
      dump = %{"Domains" => [%{"Domain" => %{"AoRs" => [aor]}}]}

      Req.Test.stub(__MODULE__, fn conn ->
        Req.Test.json(conn, %{"jsonrpc" => "2.0", "id" => 1, "result" => dump})
      end)

      {:ok, view, _} = live(conn, ~p"/app/extensions/#{ext.id}")
      assert view |> element("#online-#{ata.id}") |> render() =~ "Online"
      assert view |> element("#online-#{desk.id}") |> render() =~ "Offline"

      # Then it follows Kamailio's reports without a reload, here and on the extensions list.
      {:ok, list, _} = live(conn, ~p"/app/extensions")
      assert render(list) =~ "1 of 2 online"

      reg = fn type, device ->
        QPBX.Events.publish(%QPBX.Events.ExtensionRegistration{
          type: type,
          tenant_id: t.id,
          extension_id: ext.id,
          device: device,
          at: DateTime.utc_now()
        })

        # The page passes the event on to its devices section in a message of its own: one
        # render waits for the event, the next for that message.
        render(view)
      end

      reg.("registered", "160-desk")
      assert view |> element("#online-#{desk.id}") |> render() =~ "Online"
      assert render(list) =~ "2 of 2 online"
      reg.("unregistered", "160-fax")
      assert view |> element("#online-#{ata.id}") |> render() =~ "Offline"
      assert render(list) =~ "1 of 2 online"
    end

    test "create an extension, add a device, see its password once", %{conn: conn, tenant: t} do
      {:ok, view, _} = live(conn, ~p"/app/extensions")

      view
      |> form("#extension-form", extension: %{number: "101", name: "Reception"})
      |> render_submit()

      {path, _} = assert_redirect(view)
      {:ok, view, page} = live(conn, path)

      # A colocated hook is named for the module whose template defines it: the MAC field's
      # must be the one defined beside it.
      assert page =~ ~s(phx-hook="QPBX.Web.Tenant.DeviceProvisioningParts.MacInput")

      html =
        view
        |> form("#device-form", device: %{label: "desk", kind: "desk_phone"})
        |> render_submit()

      assert html =~ "101-desk"

      password =
        view
        |> element("#secret-password")
        |> render()
        |> then(&Regex.run(~r/>([^<]+)</, &1))
        |> List.last()

      assert String.length(password) == 24
      assert html =~ t.sip_domain
      # A single server: no outbound proxy to give.
      refute html =~ "secret-proxy"

      # Gone after "Done" and on a fresh load.
      refute view |> element("#device-secret button") |> render_click() =~ password
      {:ok, _view, html} = live(conn, path)
      refute html =~ password
    end

    test "in a cell, the device's password comes with the SIP proxy name", %{conn: conn} do
      old = Application.get_env(:qpbx, QPBX.Provisioning)
      Application.put_env(:qpbx, QPBX.Provisioning, sip_proxy: "sip.pbx.test")
      on_exit(fn -> Application.put_env(:qpbx, QPBX.Provisioning, old || []) end)
      {:ok, view, _} = live(conn, ~p"/app/extensions")

      view
      |> form("#extension-form", extension: %{number: "102", name: "Desk"})
      |> render_submit()

      {path, _} = assert_redirect(view)
      {:ok, view, _} = live(conn, path)

      view
      |> form("#device-form", device: %{label: "desk", kind: "desk_phone"})
      |> render_submit()

      assert view |> element("#secret-proxy") |> render() =~ "sip.pbx.test"
    end

    test "an analog adapter's port, a DECT base's handset: asked for those only, shown in the list",
         %{conn: conn, scope: scope} do
      {:ok, ext} = Core.create_extension(scope, %{number: "106", name: "Lobby"}, @actor)
      {:ok, view, html} = live(conn, ~p"/app/extensions/#{ext.id}")
      assert html =~ "DECT handset (optional)"

      refute view |> form("#device-form", device: %{kind: "softphone"}) |> render_change() =~
               ~s(name="device[port]")

      assert view |> form("#device-form", device: %{kind: "ata"}) |> render_change() =~
               ~s(name="device[port]")

      html =
        view
        |> form("#device-form",
          device: %{label: "ata", kind: "ata", mac: "C0:74:AD:00:00:01", port: "2"}
        )
        |> render_submit()

      assert html =~ "106-ata" and html =~ "port 2"

      html =
        view
        |> form("#device-form",
          device: %{label: "w", kind: "desk_phone", mac: "80:5E:C0:00:00:01", port: "3"}
        )
        |> render_submit()

      assert html =~ "106-w" and html =~ "handset 3"
    end

    test "call types: shown when the plan has fax; a fax box is needed", %{
      conn: conn,
      scope: scope
    } do
      {:ok, ext} = Core.create_extension(scope, %{number: "105", name: "Fax"}, @actor)
      {:ok, _, html} = live(conn, ~p"/app/extensions/#{ext.id}")
      refute html =~ "Calls it takes"

      t = Core.get_tenant(scope.tenant_id)
      {:ok, _} = Core.update_plan(t.plan, %{features: %{"fax" => true}}, @actor)
      {:ok, box} = Core.create_fax_box(scope, %{name: "Desk fax"}, @actor)
      {:ok, view, html} = live(conn, ~p"/app/extensions/#{ext.id}")
      assert html =~ "Calls it takes" and html =~ "Desk fax"

      assert view |> form("#extension-form", extension: %{call_type: "fax"}) |> render_submit() =~
               "choose the fax box its faxes go to"

      view
      |> form("#extension-form", extension: %{call_type: "mixed", fax_box_id: box.id})
      |> render_submit()

      assert %{call_type: "mixed", fax_box_id: id} = Core.get_extension!(scope, ext.id)
      assert id == box.id
    end

    test "a recording for the parties the extension calls out (#29)", %{conn: conn, scope: scope} do
      {:ok, ext} = Core.create_extension(scope, %{number: "106", name: "Sales"}, @actor)
      wav = FreePBXSample.wav()
      {:ok, p} = QPBX.Telephony.upload_prompt(scope, "Recorded call", wav, @actor)
      {:ok, view, html} = live(conn, ~p"/app/extensions/#{ext.id}")
      assert html =~ "Recorded call"

      view
      |> form("#extension-form", extension: %{announce_prompt_id: p.id})
      |> render_submit()

      assert Core.get_extension!(scope, ext.id).announce_prompt_id == p.id
      view |> form("#extension-form", extension: %{announce_prompt_id: ""}) |> render_submit()
      assert Core.get_extension!(scope, ext.id).announce_prompt_id == nil
    end

    test "call features accept local number formats", %{conn: conn, scope: scope} do
      {:ok, ext} = Core.create_extension(scope, %{number: "102", name: "Sales"}, @actor)
      {:ok, view, _} = live(conn, ~p"/app/extensions/#{ext.id}")

      view
      |> form("#extension-form",
        extension: %{forward_busy: "02-123-4567", follow_me_text: "103, 050-123-4567"}
      )
      |> render_submit()

      ext = Core.get_extension!(scope, ext.id)
      assert ext.forward_busy == "+97221234567"
      assert ext.follow_me_numbers == ["103", "+972501234567"]

      html =
        view
        |> form("#extension-form", extension: %{forward_always: "not a number"})
        |> render_submit()

      assert html =~ "an extension or an E.164 number"
    end

    test "an outbound route with trunks in failover order", %{conn: conn, scope: scope} do
      platform = Core.scope_for(platform_admin_fixture())

      {:ok, a} =
        Core.create_trunk(
          platform,
          %{name: "Partner", auth_mode: "ip", addresses: [%{host: "192.0.2.61"}]},
          @actor
        )

      {:ok, b} =
        Core.create_trunk(
          platform,
          %{name: "Cellcom", auth_mode: "ip", addresses: [%{host: "192.0.2.62"}]},
          @actor
        )

      {:ok, view, _} = live(conn, ~p"/app/routes")

      html =
        view
        |> form("#route-form",
          route: %{
            name: "Israel",
            prefixes_text: "+972",
            destination_class: "local",
            trunk_1: a.id,
            trunk_2: b.id
          }
        )
        |> render_submit()

      assert html =~ "Partner → Cellcom"
      assert [%{trunk_ids: ids}] = Core.list_routes(scope)
      assert ids == [a.id, b.id]
    end

    test "numbers: point a number at an extension", %{conn: conn, scope: scope, tenant: t} do
      platform = Core.scope_for(platform_admin_fixture())

      {:ok, trunk} =
        Core.create_trunk(
          platform,
          %{name: "P", auth_mode: "ip", addresses: [%{host: "192.0.2.63"}]},
          @actor
        )

      {:ok, did} =
        Core.create_did(
          platform,
          %{number: "+97221234567", trunk_id: trunk.id, tenant_id: t.id},
          @actor
        )

      {:ok, ext} = Core.create_extension(scope, %{number: "101", name: "Reception"}, @actor)
      {:ok, view, html} = live(conn, ~p"/app/numbers")
      assert html =~ "021234567"

      # Picking a kind shows its field: an extension list, or a number to dial.
      html =
        view
        |> form("#did-form-#{did.id}", did: %{destination_type: "extension"})
        |> render_change()

      assert html =~ ~s(name="did[destination_id]")
      refute html =~ ~s(name="did[destination_number]")

      view
      |> form("#did-form-#{did.id}",
        did: %{destination_type: "extension", destination_id: ext.id}
      )
      |> render_submit()

      assert Core.get_did!(scope, did.id).destination_id == ext.id

      view
      |> form("#did-form-#{did.id}", did: %{destination_type: "voicemail"})
      |> render_change()

      view
      |> form("#did-form-#{did.id}",
        did: %{destination_type: "voicemail", destination_id: ext.id}
      )
      |> render_submit()

      assert Core.get_did!(scope, did.id).destination_type == "voicemail"

      # Its own hold music: one of the company's prompts.
      {:ok, p} =
        QPBX.Telephony.upload_prompt(scope, "Jazz", FreePBXSample.wav(), @actor)

      {:ok, view, html} = live(conn, ~p"/app/numbers")
      assert html =~ "The company&#39;s hold music" and html =~ "Jazz"

      view
      |> form("#did-form-#{did.id}",
        did: %{destination_type: "voicemail", destination_id: ext.id, hold_prompt_id: p.id}
      )
      |> render_submit()

      assert Core.get_did!(scope, did.id).hold_prompt_id == p.id
    end

    test "office IPs are tenant SIP allow entries; too-wide prefixes refused", %{
      conn: conn,
      tenant: t
    } do
      {:ok, view, _} = live(conn, ~p"/app/office-ips")

      html =
        view
        |> form("#office-ip-form", entry: %{cidr: "198.51.100.0/8", reason: "too wide"})
        |> render_submit()

      assert html =~ "too wide for an organization entry"

      view
      |> form("#office-ip-form", entry: %{cidr: "198.51.100.9", reason: "HQ"})
      |> render_submit()

      assert [%{kind: "allow", scope: "sip", tenant_id: tid}] =
               QPBX.Firewall.list_entries(level: "tenant", tenant_id: t.id)

      assert tid == t.id
    end

    test "number format override and reset", %{conn: conn, scope: scope} do
      {:ok, view, _} = live(conn, ~p"/app/number-format")

      view
      |> form("#number-format-form", rule: %{area_code: "3"})
      |> render_submit()

      assert Core.to_e164(scope, "1234567") == {:ok, "+97231234567"}
      view |> element("#reset-format") |> render_click()
      assert Core.to_e164(scope, "1234567") == :error

      # The country is shown, not offered; in another country there is no way back either.
      refute has_element?(view, "#rule_country_code") or has_element?(view, "#rule_country")

      {:ok, _} =
        Core.put_tenant_number_rule(
          %Core.Scope{kind: :platform},
          scope.tenant_id,
          Core.number_format_of("GB"),
          {:system, "test"}
        )

      {:ok, view, _} = live(conn, ~p"/app/number-format")
      assert has_element?(view, "#rule-country", "+44")
      refute has_element?(view, "#reset-format")
    end
  end

  test "a tenant user (not admin) cannot open the configuration pages", %{conn: conn, tenant: t} do
    conn = signed_in_conn(conn, user_fixture(t, "tenant_user"))
    assert {:error, {:redirect, %{to: "/app"}}} = live(conn, ~p"/app/extensions")
  end

  describe "platform pages" do
    setup %{conn: conn},
      do: %{conn: signed_in_conn(conn, platform_admin_fixture())}

    test "a trunk with two addresses; editing keeps the stored password", %{conn: conn} do
      {:ok, view, _} = live(conn, ~p"/platform/trunks/new")

      # The "Add address" button dispatches a change event carrying addresses_sort "new".
      html =
        render_change(view, "validate", %{
          "trunk" => %{"name" => "Partner", "addresses_sort" => ["0", "new"]}
        })

      assert html =~ "trunk[addresses][1][host]"
      # Only a registration has an account to name as the caller.
      refute html =~ "trunk[from_account]"
      # Nor does a server that is not behind NAT have another address.
      refute html =~ "trunk[own_address]"

      assert render_change(view, "validate", %{"trunk" => %{"auth_mode" => "registration"}}) =~
               "trunk[from_account]"

      render_change(view, "validate", %{
        "trunk" => %{"auth_mode" => "registration", "addresses_sort" => ["0", "new"]}
      })

      view
      |> form("#trunk-form",
        trunk: %{
          name: "Partner",
          auth_mode: "registration",
          username: "acct",
          auth_username: "acct@partner.example",
          domain: "partner.example",
          password: "carrier-secret",
          emergency_location: "with_call",
          from_account: true,
          srtp: true,
          addresses: %{
            "0" => %{host: "192.0.2.71", transport: "tls"},
            "1" => %{host: "sip.partner.example", priority: 2, transport: "tls"}
          }
        }
      )
      |> render_submit()

      platform = Core.scope_for(platform_admin_fixture())
      [trunk] = Core.list_trunks(platform)
      assert Enum.map(trunk.addresses, & &1.host) == ["192.0.2.71", "sip.partner.example"]
      assert trunk.emergency_location == "with_call"
      assert trunk.from_account and trunk.srtp
      assert {"acct@partner.example", "partner.example"} = {trunk.auth_username, trunk.domain}
      assert trunk.codecs == ["PCMA", "PCMU"]

      {:ok, view, html} = live(conn, ~p"/platform/trunks/#{trunk.id}")
      refute html =~ "carrier-secret"
      view |> form("#trunk-form", trunk: %{name: "Partner IL", password: ""}) |> render_submit()
      assert Core.get_trunk!(platform, trunk.id).password == "carrier-secret"

      # Behind NAT, our address for the carrier (#128).
      old = Application.get_env(:qpbx, QPBX.Edge, [])
      on_exit(fn -> Application.put_env(:qpbx, QPBX.Edge, old) end)
      nat = Keyword.put(old, :service_ips, ["203.0.113.5", "192.168.50.10"])
      Application.put_env(:qpbx, QPBX.Edge, nat)
      {:ok, view, _} = live(conn, ~p"/platform/trunks/#{trunk.id}")
      view |> form("#trunk-form", trunk: %{own_address: "10.20.30.40"}) |> render_submit()
      assert Core.get_trunk!(platform, trunk.id).own_address == "10.20.30.40"

      # Every codec has its own box (#106); at least one is needed.
      {:ok, view, _} = live(conn, ~p"/platform/trunks/#{trunk.id}")
      codecs = &(view |> form("#trunk-form", trunk: %{codecs: &1}) |> render_submit())
      for c <- QPBX.Core.Trunk.codecs(), do: assert(has_element?(view, "input[value=#{c}]"))
      # As a browser sends it with every box empty.
      none = %{"trunk" => %{"codecs" => [""]}}
      html = render_change(view, "validate", none)
      assert html =~ "should have at least 1 item"
      refute html =~ "carrier-secret"
      # What was typed stays while the rest is filled in.
      typed = Ecto.UUID.generate()
      html = render_change(view, "validate", %{"trunk" => %{"password" => typed}})
      assert html =~ typed
      codecs.(["PCMA", "G722", "G729"])
      assert Core.get_trunk!(platform, trunk.id).codecs == ["PCMA", "G722", "G729"]
    end

    test "the platform's limits: saved, refused past the most, the same through the API", %{
      conn: conn
    } do
      {:ok, view, _} = live(conn, ~p"/platform/limits")
      form = &form(view, "#limits-form", platform_limits: &1)

      assert render_submit(form.(%{session_hours: "13"})) =~
               "must be less than or equal to 12"

      assert render_submit(form.(%{session_hours: "8"})) =~ "Saved."
      assert QPBX.Core.platform_limits().session_hours == 8

      # The directory's own only there.
      refute has_element?(view, "[name='platform_limits[directory_names_per_cell]']")
      refute has_element?(view, "[name='platform_limits[directory_taken_per_organization]']")
      QPBX.DirectoryNginx.setup_directory()
      QPBX.Directory.Reservations.joined()
      {:ok, view, _} = live(conn, ~p"/platform/limits")

      form =
        form(view, "#limits-form",
          platform_limits: %{
            directory_names_per_cell: "5000",
            directory_taken_per_organization: "50"
          }
        )

      assert render_submit(form) =~ "Saved."

      assert %{directory_names_per_cell: 5000, directory_taken_per_organization: 50} =
               QPBX.Core.platform_limits()
    end

    test "dates read the platform's way, and follow the setting", %{conn: conn} do
      {:ok, _} =
        QPBX.Firewall.create_entry(
          %{
            level: "platform",
            kind: "block",
            scope: "sip",
            cidr: "198.51.100.40",
            reason: "x",
            expires_at: ~U[2036-12-05 04:19:06Z]
          },
          {:system, "t"}
        )

      assert {:ok, _, html} = live(conn, ~p"/platform/firewall")
      assert html =~ "05/12/2036 04:19:06"

      {:ok, view, _} = live(conn, ~p"/platform/settings")

      view
      |> form("#defaults-form", defaults: %{date_format: "mdy", clock: "12"})
      |> render_submit()

      assert {:ok, _, html} = live(conn, ~p"/platform/firewall")
      assert html =~ "12/05/2036 4:19:06 AM"
    end

    test "faxes by email: the limits saved, one out of range refused", %{conn: conn} do
      {:ok, view, _} = live(conn, ~p"/platform/protection")
      form = &form(view, "#fax-mail-form", fax_mail: %{block_minutes: &1})
      assert render_submit(form.("1")) =~ "must be greater than or equal to 5"
      assert render_submit(form.("90")) =~ "Saved."
      assert QPBX.Fax.mail_settings().block_minutes == 90
    end

    test "SIP protection: settings saved; bans listed and lifted", %{conn: conn} do
      {:ok, view, _} = live(conn, ~p"/platform/protection")

      html =
        view
        |> form("#protection-form", settings: %{register_per_minute: 45, ban_seconds: 5})
        |> render_submit()

      assert html =~ "must be greater than or equal to 60"

      view
      |> form("#protection-form", settings: %{register_per_minute: 45, ban_seconds: 600})
      |> render_submit()

      assert QPBX.Edge.get_settings().register_per_minute == 45

      QPBX.Repo.insert!(%QPBX.Edge.Ban{
        key: "203.0.113.70|5060",
        ip: "203.0.113.70",
        port: 5060,
        reason: "rate",
        expires_at: DateTime.utc_now() |> DateTime.add(600) |> DateTime.truncate(:second)
      })

      {:ok, view, html} = live(conn, ~p"/platform/protection")
      assert html =~ "203.0.113.70"
      view |> element("#lift-203-0-113-70-5060") |> render_click()
      assert QPBX.Edge.list_bans() == []
    end

    test "fraud protection: settings saved; a blocked tenant listed and lifted", %{
      conn: conn,
      tenant: t
    } do
      {:ok, view, _} = live(conn, ~p"/platform/fraud")

      html =
        view |> form("#fraud-form", settings: %{international_spike_calls: 0}) |> render_submit()

      assert html =~ "must be greater than or equal to 1"

      view
      |> form("#fraud-form", settings: %{international_spike_calls: 7, block_hours: 2})
      |> render_submit()

      assert QPBX.Telephony.fraud_settings().international_spike_calls == 7

      b =
        QPBX.Repo.insert!(%QPBX.Telephony.Fraud.Block{
          tenant_id: t.id,
          reason: "international_spike",
          until: DateTime.utc_now() |> DateTime.add(3600) |> DateTime.truncate(:second)
        })

      {:ok, view, html} = live(conn, ~p"/platform/fraud")
      assert html =~ t.name and html =~ "Spike of costly calls"
      view |> element("#lift-#{b.id}") |> render_click()
      assert QPBX.Telephony.list_fraud_blocks() == []
    end

    test "numbers, classes and emergency routes", %{conn: conn, tenant: t} do
      platform = Core.scope_for(platform_admin_fixture())

      {:ok, trunk} =
        Core.create_trunk(
          platform,
          %{name: "P", auth_mode: "ip", addresses: [%{host: "192.0.2.72"}]},
          @actor
        )

      {:ok, view, _} = live(conn, ~p"/platform/numbers")

      view
      |> form("#did-form", did: %{number: "02-765-4321", trunk_id: trunk.id, tenant_id: t.id})
      |> render_submit()

      assert [%{number: "+97227654321"}] = Core.list_dids(platform)

      {:ok, view, _} = live(conn, ~p"/platform/numbering")

      view
      |> form("#class-form", number_class: %{prefix: "+9725", class: "mobile"})
      |> render_submit()

      view
      |> form("#emergency-form", emergency_route: %{number: "100", trunk_id: trunk.id})
      |> render_submit()

      assert [%{prefix: "+9725"}] = Core.list_number_classes()
      assert [%{number: "100"}] = Core.list_emergency_routes()
    end
  end
end
