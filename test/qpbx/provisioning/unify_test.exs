defmodule QPBX.Provisioning.UnifyTest do
  use QPBX.Web.ConnCase, async: false
  import QPBX.Fixtures
  alias QPBX.{Core, Provisioning, Repo}
  alias QPBX.Provisioning.Unify
  import Ecto.Query

  @actor {:system, "test"}
  @mac "0001e3123456"

  setup do
    t = tenant_fixture()
    Repo.update!(Ecto.Changeset.change(t, timezone: "Asia/Jerusalem"))
    scope = Core.scope_for(user_fixture(t, "tenant_admin"))
    {:ok, ext} = Core.create_extension(scope, %{number: "101", name: "Front & desk"}, @actor)
    {:ok, _} = Core.create_extension(scope, %{number: "102", name: "Back"}, @actor)
    attrs = %{label: "", kind: "desk_phone", mac: "00:01:E3:12:34:56", model: "OpenStage 60"}
    {:ok, dev, pw} = Core.add_device(scope, ext, attrs, @actor)
    %{t: t, scope: scope, dev: dev, pw: pw}
  end

  # A phone's message, as Pentagrid captured one.
  defp message(reason, items, attrs \\ "") do
    """
    <?xml version="1.0" encoding="utf-8"?>
    <WorkpointMessage xmlns="http://www.siemens.com/DLS" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:schemaLocation="http://www.siemens.com/DLS">
    <Message nonce="D5AFD7A47752175FF354867D94A61AE0" maxItems="-1">
    <ReasonForContact#{attrs}>#{reason}</ReasonForContact>
    <ItemList>#{for {k, v} <- items, do: ~s(<Item name="#{k}">#{v}</Item>)}</ItemList>
    </Message>
    </WorkpointMessage>
    """
  end

  @items [
    {"mac-addr", "00:01:e3:12:34:56"},
    {"device-type", "OpenStage 60"},
    {"software-version", "V3 R5.21.0"},
    {"e164", ""}
  ]

  defp post_wpi(body) do
    build_conn()
    |> put_req_header("content-type", "text/xml")
    |> post("/DeploymentService/LoginService", body)
  end

  defp items(xml) do
    ~r/<Item name="([^"]+)"(?: index="(\d+)")?>([^<]*)<\/Item>/
    |> Regex.scan(xml, capture: :all_but_first)
    |> Map.new(fn
      [k, "", v] -> {k, v}
      [k, i, v] -> {"#{k}/#{i}", v}
    end)
  end

  defp action(xml), do: Regex.run(~r/<Action>(\w+)<\/Action>/, xml) |> List.last()

  test "the exchange: all items asked for, the settings with the password once, then the end",
       %{t: t, dev: dev, pw: pw} do
    c = post_wpi(message("start-up", Enum.take(@items, 2)))
    assert c.status == 200
    assert get_resp_header(c, "content-type") |> hd() =~ "text/xml"
    assert c.resp_body =~ ~s(<DlsMessage xmlns="http://www.siemens.com/DLS")
    assert c.resp_body =~ ~s(<Message nonce="D5AFD7A47752175FF354867D94A61AE0">)
    assert action(c.resp_body) == "ReadAllItems"

    read = ~s( action="ReadAllItems" status="accepted")
    c = post_wpi(message("reply-to", @items, read))
    assert action(c.resp_body) == "WriteItems"
    s = items(c.resp_body)
    host = t.sip_domain

    assert %{
             "e164" => "101",
             "sip-user-id" => "101",
             "sip-name" => "Front &amp; desk",
             "reg-addr" => ^host,
             "reg-port" => "5061",
             "registrar-addr" => ^host,
             "sgnl-gateway-addr-user" => ^host,
             "sip-transport-user" => "2",
             "reg-ttl" => "120",
             "voice-mail-e164" => "*97",
             "blf-code" => "**",
             "auto-daylight-save" => "false"
           } = s

    assert s["sip-pwd"] == pw
    assert s["sntp-tz-offset"] == "120"
    assert s["daylight-save"] in ["true", "false"]
    refute Core.provisioning_first_fetch?(Repo.reload!(dev))

    c = post_wpi(message("reply-to", [], ~s( action="WriteItems" status="accepted")))
    assert action(c.resp_body) == "CleanUp"
    refute c.resp_body =~ "<ItemList>"

    # Again later: everything but the password.
    s = items(post_wpi(message("reply-to", @items, read)).resp_body)
    assert s["e164"] == "101"
    refute Map.has_key?(s, "sip-pwd")

    logs =
      Repo.all(from l in Provisioning.Log, where: l.device_id == ^dev.id, order_by: l.inserted_at)

    assert ["first_fetch", "ok"] = Enum.map(logs, & &1.result)
    assert hd(logs).user_agent == "OpenStage 60 V3 R5.21.0"
  end

  test "keys: busy lamps with labels, empty keys cleared, the line left; as many as the model has",
       %{scope: scope, dev: dev} do
    {:ok, _} =
      Core.save_device_keys(
        scope,
        dev.id,
        [%{position: 2, extension: "102", label: "Back"}],
        @actor
      )

    s =
      items(
        post_wpi(message("reply-to", @items, ~s( action="ReadAllItems" status="accepted"))).resp_body
      )

    assert %{
             "function-key-def/2" => "59",
             "stimulus-led-control-uri/2" => "102",
             "key-label/2" => "Back",
             "function-key-def/3" => "0",
             "function-key-def/8" => "0"
           } = s

    refute Map.has_key?(s, "function-key-def/1") or Map.has_key?(s, "function-key-def/9")

    for {model, n} <- [
          {"OpenStage 40", 6},
          {"OpenStage 60", 8},
          {"OpenStage 80", 9},
          {"OpenStage 20", 0},
          {"OpenScape Desk Phone CP400", 16},
          {nil, 16}
        ],
        do: assert(Unify.key_count(model) == n, model || "no model")
  end

  test "a MAC that is no device here, local changes: the end; nonsense and entities: 400" do
    unknown = [{"mac-addr", "00:01:e3:99:99:99"}, {"device-type", "OpenStage 40"}]
    c = post_wpi(message("reply-to", unknown, ~s( action="ReadAllItems" status="accepted")))
    assert action(c.resp_body) == "CleanUp"
    assert action(post_wpi(message("local-changes", [])).resp_body) == "CleanUp"

    assert post_wpi("<hello/>").status == 400

    evil =
      ~s(<?xml version="1.0"?><!DOCTYPE x [<!ENTITY a "aaaa">]>) <> message("start-up", [])

    assert post_wpi(evil).status == 400
    assert post_wpi(message("start-up", []) |> String.replace("D5AF", "<x>")).status == 400
  end

  test "another brand's MAC gets nothing; a device without a model takes the phone's", %{
    scope: scope,
    dev: dev
  } do
    ext = Core.get_extension!(scope, dev.extension_id)
    yealink = %{label: "y", kind: "desk_phone", mac: "80:5E:C0:11:22:33", model: "T46U"}
    {:ok, _, _} = Core.add_device(scope, ext, yealink, @actor)
    asked = [{"mac-addr", "80:5e:c0:11:22:33"}, {"device-type", "OpenStage 60"}]
    reply = ~s( action="ReadAllItems" status="accepted")
    assert action(post_wpi(message("reply-to", asked, reply)).resp_body) == "CleanUp"

    blank = %{label: "b", kind: "desk_phone", mac: "00:01:E3:65:43:21"}
    {:ok, plain, _} = Core.add_device(scope, ext, blank, @actor)
    asked = [{"mac-addr", "00:01:e3:65:43:21"}, {"device-type", "OpenStage 40"}]
    assert action(post_wpi(message("reply-to", asked, reply)).resp_body) == "WriteItems"
    assert Repo.reload!(plain).model == "OpenStage 40"
    # Later exchanges (no password of its own) still get its settings.
    assert action(post_wpi(message("reply-to", asked, reply)).resp_body) == "WriteItems"
  end

  test "parse: items by name, indexed ones by name and index, escapes undone" do
    body =
      message(
        "reply-to",
        [{"mac-addr", "00-01-E3-12-34-56"}, {"key-label", "A &amp; B"}],
        ~s( action="ReadAllItems" status="accepted")
      )
      |> String.replace(~s(<Item name="key-label">), ~s(<Item name="key-label" index="3">))

    assert {:ok, msg} = Unify.parse(body)
    assert %{reason: "reply-to", action: "ReadAllItems", status: "accepted"} = msg
    assert msg.items["key-label/3"] == "A & B"
    assert Unify.mac(msg) == @mac
  end
end
