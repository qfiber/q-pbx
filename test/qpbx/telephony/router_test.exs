defmodule QPBX.Telephony.RouterTest do
  use ExUnit.Case, async: true
  alias QPBX.Core.{NumberRule, OutboundRoute, RingGroup}
  alias QPBX.Telephony.Router

  @domain "acme.pbx.test"

  defp ext(number, opts \\ []) do
    devices = Keyword.get(opts, :devices, ["#{number}-desk"])

    Map.merge(
      %{
        id: "ext-#{number}",
        number: number,
        name: "Ext #{number}",
        external_caller_id: nil,
        dnd: false,
        call_waiting: true,
        forward_always: nil,
        forward_busy: nil,
        forward_no_answer: nil,
        no_answer_seconds: 20,
        follow_me_enabled: false,
        follow_me_numbers: [],
        devices: for(u <- devices, do: %{sip_credential: %{username: u}})
      },
      Map.new(Keyword.drop(opts, [:devices]))
    )
  end

  defp trunk(id, edge, opts \\ []) do
    Map.merge(
      %{
        id: id,
        edge_id: edge,
        enabled: true,
        caller_id_mode: "tenant_numbers",
        codecs: ["PCMA", "PCMU"],
        default_caller_id: nil,
        srtp: false,
        tenant_id: nil
      },
      Map.new(opts)
    )
  end

  defp route(trunk_ids, opts) do
    struct(
      OutboundRoute,
      Keyword.merge(
        [
          name: "r",
          prefixes: [],
          position: 0,
          enabled: true,
          strip_digits: 0,
          add_prefix: "",
          trunk_ids: trunk_ids
        ],
        opts
      )
    )
  end

  defp did(number, opts \\ []) do
    Map.merge(
      %{
        id: "did-#{number}",
        number: number,
        tenant_id: "t1",
        alias_of_id: nil,
        destination_type: nil,
        destination_id: nil,
        destination_number: nil
      },
      Map.new(opts)
    )
  end

  defp ctx(opts \\ []) do
    exts = Keyword.get(opts, :extensions, [ext("101"), ext("102")])

    dids =
      Keyword.get(opts, :dids, [
        did("+97221234567", destination_type: "extension", destination_id: "ext-102")
      ])

    %{
      tenant: %{
        tenant: %{id: "t1", sip_domain: @domain, timezone: "Asia/Jerusalem"},
        rule: struct(NumberRule, QPBX.Core.number_format_of("IL")),
        extensions: exts,
        routes: Keyword.get(opts, :routes, [route(["partner", "cellcom"], prefixes: ["+972"])]),
        dids: dids,
        ring_groups: Keyword.get(opts, :ring_groups, []),
        time_conditions: Keyword.get(opts, :time_conditions, []),
        holidays: Keyword.get(opts, :holidays, []),
        ivrs: Keyword.get(opts, :ivrs, []),
        announcements: Keyword.get(opts, :announcements, []),
        voice_agents: Keyword.get(opts, :voice_agents, []),
        contacts: Keyword.get(opts, :contacts, %{names: %{}, speed_dials: %{}}),
        conferences: Keyword.get(opts, :conferences, []),
        parking: Keyword.get(opts, :parking, %QPBX.Core.ParkingLot{})
      },
      platform: %{
        home_class: "local",
        abroad_class: "international",
        class_order: ~w(local mobile international premium),
        trunks:
          Map.new(
            Keyword.get(opts, :trunks, [trunk("partner", 1), trunk("cellcom", 2)]),
            &{&1.id, &1}
          ),
        emergency:
          Keyword.get(opts, :emergency, [
            %{number: "100", country_code: "972", trunk_id: "partner"}
          ]),
        classes: [],
        default_rule: struct(NumberRule, QPBX.Core.number_format_of("IL"))
      },
      dids: Map.new(dids, &{&1.number, &1}),
      in_use: Keyword.get(opts, :in_use, MapSet.new()),
      now: Keyword.get(opts, :now)
    }
    |> with_rules([])
  end

  defp group(strategy, members, opts \\ []) do
    struct(
      RingGroup,
      Keyword.merge(
        [
          id: "rg-#{strategy}",
          name: "Sales",
          number: "600",
          strategy: strategy,
          ring_seconds: 15,
          members:
            for(
              m <- members,
              do:
                if(String.starts_with?(m, "+"),
                  do: %RingGroup.Member{type: "external", number: m},
                  else: %RingGroup.Member{type: "extension", extension_id: "ext-#{m}"}
                )
            )
        ],
        opts
      )
    )
  end

  test "*68 alone, with a time or 0: the calling extension's wake-up call (#52)" do
    assert %{op: :wakeup_set, digits: ""} = from_phone("*68")
    assert %{op: :wakeup_set, digits: "0730"} = from_phone("*680730")
    assert %{op: :wakeup_set, digits: "0"} = from_phone("*680")
  end

  test "listen, whisper and barge-in codes with an extension (#51); an unknown one refused" do
    assert %{op: :listen, mode: "listen", ext_id: "ext-102", number: "102"} = from_phone("*30102")
    assert %{op: :listen, mode: "whisper"} = from_phone("*31102")
    assert %{op: :listen, mode: "barge"} = from_phone("*32102")
    assert %{op: :reject} = from_phone("*30999")
  end

  test "a speed dial calls its contact's main number through the routes" do
    book = %{names: %{}, speed_dials: %{"55" => "+97231234567"}}
    assert %{op: :dial, dial: dial} = from_phone("55", ctx(contacts: book))
    assert dial =~ "031234567" or dial =~ "97231234567"
    assert %{op: :reject} = from_phone("55")
  end

  defp from_phone(dest, ctx \\ ctx()),
    do: Router.plan(%{source: :device, auth_user: "101-desk", destination: dest}, ctx)

  # Follows the tree: the action after the given outcomes.
  defp walk(action, []), do: action
  defp walk(action, [o | rest]), do: walk(Map.fetch!(action, o), rest)

  describe "phone to extension" do
    test "a device registered over IPv6 is dialled through FreeSWITCH's IPv6 profile" do
      ctx = ctx(extensions: [ext("101"), ext("102", devices: ["102-desk", "102-mobile"])])
      QPBX.Telephony.device_contact("102-mobile", @domain, "fd51:7b0::5:5060", "udp")
      on_exit(fn -> QPBX.Telephony.device_contact("102-mobile", @domain, nil, nil) end)
      a = from_phone("102", ctx)
      assert a.dial =~ "sofia/qpbx/102-desk@#{@domain}"
      assert a.dial =~ "sofia/qpbx6/102-mobile@#{@domain}"

      # Back on IPv4 (or gone): the IPv4 profile again.
      QPBX.Telephony.device_contact(
        "102-mobile",
        String.upcase(@domain),
        "203.0.113.5:5060",
        "udp"
      )

      assert from_phone("102", ctx).dial =~ "sofia/qpbx/102-mobile@#{@domain}"
    end

    test "a device registered on a cell's other edge is dialled through that edge" do
      ctx = ctx(extensions: [ext("101"), ext("102", devices: ["102-desk", "102-mobile"])])
      QPBX.Telephony.device_contact("102-mobile", @domain, "203.0.113.5:5060", "udp", "10.0.0.2")
      on_exit(fn -> QPBX.Telephony.device_contact("102-mobile", @domain, nil, nil) end)
      a = from_phone("102", ctx)
      assert a.dial =~ "sip_route_uri=sip:10.0.0.2:5060]sofia/qpbx/102-mobile@"
      # Not known (or this server's own edge): the default edge.
      assert a.dial =~ "sip_route_uri=sip:127.0.0.1:5060]sofia/qpbx/102-desk@"
    end

    test "a device registered over TLS is offered SRTP; the others plain RTP" do
      ctx = ctx(extensions: [ext("101"), ext("102", devices: ["102-desk", "102-mobile"])])
      QPBX.Telephony.device_contact("102-mobile", @domain, "203.0.113.5:40000", "tls")
      on_exit(fn -> QPBX.Telephony.device_contact("102-mobile", @domain, nil, nil) end)
      a = from_phone("102", ctx)

      assert a.dial =~
               "[media_mix_inbound_outbound_codecs=true,qpbx_callee=102,rtp_secure_media_outbound=optional,sip_invite_domain=#{@domain},sip_route_uri=sip:127.0.0.1:5060]sofia/qpbx/102-mobile@"

      assert a.dial =~
               "[media_mix_inbound_outbound_codecs=true,qpbx_callee=102,sip_invite_domain=#{@domain},sip_route_uri=sip:127.0.0.1:5060]sofia/qpbx/102-desk@"

      # Over IPv6 too; and back on UDP, plain again.
      QPBX.Telephony.device_contact("102-mobile", @domain, "fd51:7b0::5:5061", "tls")

      assert from_phone("102", ctx).dial =~
               "rtp_secure_media_outbound=optional,sip_invite_domain=#{@domain},sip_route_uri=sip:127.0.0.1:5060]sofia/qpbx6/102-mobile@"

      QPBX.Telephony.device_contact("102-mobile", @domain, "203.0.113.5:5060", "udp")
      refute from_phone("102", ctx).dial =~ "rtp_secure_media"
    end

    test "a dial planned while a mobile app slept takes its registration at the dial" do
      ctx = ctx(extensions: [ext("101"), ext("102", devices: ["102-desk", "102-mobile"])])
      on_exit(fn -> QPBX.Telephony.device_contact("102-mobile", @domain, nil, nil) end)
      planned = from_phone("102", ctx).dial
      refute planned =~ "rtp_secure_media"

      # Woken: it registers over TLS on IPv6.
      QPBX.Telephony.device_contact("102-mobile", @domain, "fd51:7b0::5:5061", "tls")
      now = Router.refresh_device_legs(planned)

      assert now =~
               "[media_mix_inbound_outbound_codecs=true,qpbx_callee=102,rtp_secure_media_outbound=optional,sip_invite_domain=#{@domain},sip_route_uri=sip:127.0.0.1:5060]sofia/qpbx6/102-mobile@#{@domain}"

      assert now =~
               "[media_mix_inbound_outbound_codecs=true,qpbx_callee=102,sip_invite_domain=#{@domain},sip_route_uri=sip:127.0.0.1:5060]sofia/qpbx/102-desk@#{@domain}"

      assert String.starts_with?(now, "{origination_caller_id_name=Ext 101")

      # Gone again: back to plain, IPv4.
      QPBX.Telephony.device_contact("102-mobile", @domain, nil, nil)
      assert Router.refresh_device_legs(now) == planned
    end

    test "all devices of the extension ring together, through Kamailio, with the caller's extension" do
      ctx = ctx(extensions: [ext("101"), ext("102", devices: ["102-desk", "102-mobile"])])
      a = from_phone("102", ctx)
      assert %{op: :dial, timeout: 20, ext_id: "ext-102"} = a
      assert a.dial =~ "{origination_caller_id_name=Ext 101,origination_caller_id_number=101}"

      assert a.dial =~
               "[media_mix_inbound_outbound_codecs=true,qpbx_callee=102,sip_invite_domain=#{@domain},sip_route_uri=sip:127.0.0.1:5060]sofia/qpbx/102-desk@#{@domain},"

      assert a.dial =~
               "[media_mix_inbound_outbound_codecs=true,qpbx_callee=102,sip_invite_domain=#{@domain},sip_route_uri=sip:127.0.0.1:5060]sofia/qpbx/102-mobile@#{@domain}"

      # Unanswered or busy: the mailbox takes a message (the call ends if there is none).
      assert %{
               op: :voicemail,
               ext_id: "ext-102",
               ext_number: "102",
               reason: :busy,
               otherwise: %{cause: "USER_BUSY"}
             } =
               walk(a, [:busy])

      assert %{op: :voicemail, reason: :unavailable, otherwise: %{cause: "NO_ANSWER"}} =
               walk(a, [:no_answer])
    end

    test "an unknown device is refused; an extension without devices is unanswered" do
      assert %{op: :reject, cause: "CALL_REJECTED"} =
               Router.plan(%{source: :device, auth_user: "999-x", destination: "102"}, ctx())

      ctx = ctx(extensions: [ext("101"), ext("102", devices: [])])
      assert %{op: :voicemail, reason: :unavailable} = from_phone("102", ctx)
    end
  end

  test "*97 is the caller's own mailbox" do
    assert %{op: :voicemail_menu} = from_phone("*97", ctx(extensions: [ext("101")]))
  end

  describe "extension features" do
    test "do not disturb is busy, or forward-on-busy" do
      assert %{op: :voicemail, reason: :busy} =
               from_phone("102", ctx(extensions: [ext("101"), ext("102", dnd: true)]))

      a =
        from_phone(
          "102",
          ctx(extensions: [ext("101"), ext("102", dnd: true, forward_busy: "103"), ext("103")])
        )

      assert a.dial =~ "103-desk@"
    end

    test "call waiting off: an extension on a call is busy" do
      ctx =
        ctx(
          extensions: [ext("101"), ext("102", call_waiting: false)],
          in_use: MapSet.new(["ext-102"])
        )

      assert %{op: :voicemail, reason: :busy} = from_phone("102", ctx)
      # With call waiting on (the default) it rings.
      assert %{op: :dial} = from_phone("102", %{ctx | in_use: MapSet.new()})
    end

    test "forward always, to an extension or an outside number (shown with the tenant's number)" do
      a =
        from_phone(
          "102",
          ctx(extensions: [ext("101"), ext("102", forward_always: "103"), ext("103")])
        )

      assert a.dial =~ "103-desk@" and not (a.dial =~ "102-desk")

      a =
        from_phone(
          "102",
          ctx(extensions: [ext("101"), ext("102", forward_always: "+972501234567")])
        )

      assert a.dial =~ "sip_h_X-QPBX-Trunk-Edge=1"
      assert a.dial =~ "origination_caller_id_number=+97221234567"
      # Only the carrier's codecs, whatever the calling phone negotiated.
      assert a.dial =~ "absolute_codec_string=^^:PCMA:PCMU,"
      assert a.dial =~ "sofia/qpbx/+972501234567@127.0.0.1:5060"
    end

    test "an IPv6 carrier is called through FreeSWITCH's IPv6 profile" do
      ctx =
        ctx(
          extensions: [ext("101"), ext("102", forward_always: "+972501234567")],
          trunks: [
            trunk("partner", 1, addresses: [%{host: "2001:db8::50", port: 5060}]),
            trunk("cellcom", 2)
          ]
        )

      a = from_phone("102", ctx)

      assert a.dial =~
               "sip_invite_to_uri=<sip:+972501234567@[2001:db8::50]>]sofia/qpbx6/+972501234567@127.0.0.1:5060"
    end

    test "the From towards a carrier: a registration trunk's registrar; FreeSWITCH's own with no service address" do
      reg =
        trunk("partner", 1,
          auth_mode: "registration",
          addresses: [
            %{host: "sip.carrier.example", port: 5060},
            %{host: "sip2.carrier.example", port: 5060}
          ]
        )

      ctx =
        ctx(
          extensions: [ext("101"), ext("102", forward_always: "+972501234567")],
          trunks: [reg, trunk("cellcom", 2)]
        )

      a = from_phone("102", ctx)
      # The From, the request line and the To name the registrar; Kamailio takes it from there.
      assert a.dial =~
               "sip_invite_domain=sip.carrier.example,sip_route_uri=sip:127.0.0.1:5060]sofia/qpbx/+972501234567@sip.carrier.example"

      # The dial leaves a carrier's leg as planned (only phones' legs are rebuilt).
      assert Router.refresh_device_legs(a.dial) == a.dial

      # An IP trunk, no service address configured (as in these tests).
      ctx = ctx(extensions: [ext("101"), ext("102", forward_always: "+972501234567")])
      refute from_phone("102", ctx).dial =~ "sip_invite_domain"
    end

    test "special numbers go to the carrier as dialled, through the route for any number" do
      ctx =
        ctx(routes: [route(["partner"], prefixes: ["+97250"]), route(["cellcom"], position: 1)])

      for n <- ~w(106 *2421 1700123456 1800123456 1599123456) do
        a = from_phone(n, ctx)
        assert a.dial =~ "sofia/qpbx/#{n}@127.0.0.1:5060", n
        assert a.dial =~ "sip_h_X-QPBX-Trunk-Edge=2", n
        assert a.trunk_call.class == "local"
      end

      # The emergency number and a tenant's own extension come first.
      assert from_phone("100", ctx).dial =~ "sofia/qpbx/100@"
      assert from_phone("102", ctx).dial =~ "102-desk@"
      # Not in the list: still a number to make E.164, or not found.
      assert %{op: :reject, cause: "UNALLOCATED_NUMBER"} = from_phone("1234", ctx)
      # No route for any number: nowhere to send it.
      assert %{op: :reject, cause: "NO_ROUTE_DESTINATION"} =
               from_phone("106", ctx(routes: [route(["partner"], prefixes: ["+972"])]))
    end

    test "busy and no-answer forwarding" do
      ctx =
        ctx(
          extensions: [
            ext("101"),
            ext("102", forward_busy: "103", forward_no_answer: "104", no_answer_seconds: 15),
            ext("103"),
            ext("104")
          ]
        )

      a = from_phone("102", ctx)
      assert a.timeout == 15
      assert walk(a, [:busy]).dial =~ "103-desk@"
      assert walk(a, [:no_answer]).dial =~ "104-desk@"
      assert walk(a, [:failed]).dial =~ "104-desk@"
    end

    test "follow-me rings its numbers after the devices, then forward-on-no-answer" do
      e =
        ext("102",
          follow_me_enabled: true,
          follow_me_numbers: ["103", "+972501234567"],
          forward_no_answer: "104"
        )

      a = from_phone("102", ctx(extensions: [ext("101"), e, ext("103"), ext("104")]))
      fm = walk(a, [:no_answer])
      assert fm.dial =~ "103-desk@" and fm.dial =~ "sofia/qpbx/+972501234567@127.0.0.1:5060"
      assert walk(fm, [:no_answer]).dial =~ "104-desk@"
      carrier_leg_like_a_direct_call(fm.dial)
    end

    test "forwarding loops stop" do
      ctx =
        ctx(
          extensions: [
            ext("101"),
            ext("102", forward_always: "103"),
            ext("103", forward_always: "102")
          ]
        )

      assert %{op: :reject} = from_phone("102", ctx)
    end
  end

  describe "phone to an outside number" do
    test "local dialling to E.164; trunks in failover order; busy and no answer are final" do
      ctx = ctx(extensions: [ext("101", external_caller_id: "+97239999999"), ext("102")])
      a = from_phone("02-765-4321", ctx)

      assert a.dial =~ "sip_h_X-QPBX-Trunk-Edge=1" and
               a.dial =~ "sofia/qpbx/+97227654321@127.0.0.1:5060"

      assert a.dial =~ "origination_caller_id_number=+97239999999"
      # The company's call settings: 60 seconds until it sets its own.
      assert a.timeout == 60
      assert walk(a, [:failed]).dial =~ "sip_h_X-QPBX-Trunk-Edge=2"
      assert walk(a, [:failed, :failed]) == %{op: :reject, cause: "NORMAL_TEMPORARY_FAILURE"}
      assert walk(a, [:busy]) == %{op: :reject, cause: "USER_BUSY"}
      assert walk(a, [:no_answer]) == %{op: :reject, cause: "NO_ANSWER"}
    end

    test "a trunk that must show its own number; disabled trunks skipped; the number rewritten for the carrier" do
      ctx =
        ctx(
          trunks: [
            trunk("partner", 1, enabled: false),
            trunk("cellcom", 2, caller_id_mode: "own_number", default_caller_id: "+97231111111")
          ],
          routes: [
            route(["partner", "cellcom"], prefixes: ["+972"], strip_digits: 3, add_prefix: "0")
          ]
        )

      a = from_phone("0501234567", ctx)

      assert a.dial =~ "sip_h_X-QPBX-Trunk-Edge=2" and
               a.dial =~ "origination_caller_id_number=+97231111111"

      assert a.dial =~ "sofia/qpbx/0501234567@127.0.0.1:5060"
      assert walk(a, [:failed]).op == :reject
    end

    test "no route, or a number that is not one" do
      assert %{op: :reject, cause: "NO_ROUTE_DESTINATION"} = from_phone("0044207946000", ctx())
      assert %{op: :reject, cause: "UNALLOCATED_NUMBER"} = from_phone("*99", ctx())
    end

    test "emergency numbers always use their trunk" do
      a = from_phone("100", ctx(routes: []))
      assert a.dial =~ "sip_h_X-QPBX-Trunk-Edge=1" and a.dial =~ "sofia/qpbx/100@127.0.0.1:5060"
      # Free: no class for billing.
      refute a.dial =~ "qpbx_class"
    end

    test "emergency numbers of the company's own country only (#57)" do
      us = [%{number: "911", country_code: "1", trunk_id: "cellcom"}]
      both = [%{number: "100", country_code: "972", trunk_id: "partner"} | us]
      # An Israeli company: 911 is not its emergency number (no route for it either).
      assert %{op: :reject} = from_phone("911", ctx(routes: [], emergency: both))
      # An American one: 911 through its trunk; Israel's 100 is not its own.
      c = ctx(routes: [], emergency: both)

      c =
        put_in(c, [:tenant, :rule], %{
          struct(NumberRule, QPBX.Core.number_format_of("IL"))
          | country_code: "1"
        })

      assert %{trunk_call: %{emergency: true}} = a = from_phone("911", c)
      assert a.dial =~ "sip_h_X-QPBX-Trunk-Edge=2"
      refute match?(%{trunk_call: %{emergency: true}}, from_phone("100", c))
    end

    test "the outside-line prefix is taken off; emergency numbers with and without it (#87)" do
      c = put_in(ctx(), [:tenant, :call_settings], %QPBX.Core.CallSettings{outside_prefix: "9"})

      a = from_phone("90501234567", c)
      assert a.dial =~ "sofia/qpbx/+972501234567@"
      # Without it: still dialled (the company does not require it); inside numbers as before.
      assert from_phone("0501234567", c).dial =~ "sofia/qpbx/+972501234567@"
      assert from_phone("102", c).dial =~ "102-desk"
      # After the prefix only an outside number: 9102 is not extension 102.
      refute to_string(from_phone("9102", c)[:dial]) =~ "102-desk"

      for n <- ["100", "9100"],
          do:
            assert(
              %{trunk_call: %{emergency: true}} = from_phone(n, put_in(c, [:tenant, :routes], []))
            )

      required = put_in(c, [:tenant, :call_settings, Access.key(:outside_prefix_only)], true)
      assert %{op: :reject, cause: "UNALLOCATED_NUMBER"} = from_phone("0501234567", required)
      assert from_phone("90501234567", required).dial =~ "sofia/qpbx/+972501234567@"
      assert %{trunk_call: %{emergency: true}} = from_phone("100", required)
      assert from_phone("102", required).dial =~ "102-desk"
      assert {"0501234567", true} = Router.without_prefix(c.tenant, "90501234567")
      assert {"9", false} = Router.without_prefix(c.tenant, "9")
    end

    test "an emergency call shows the company's number, even through an own-number carrier (#57)" do
      # The extension has none of its own: the company's first number.
      a = from_phone("100", ctx(routes: []))
      assert a.dial =~ "origination_caller_id_number=+97221234567"
      assert a.trunk_call.callback == %{number: "+97221234567", ext_id: "ext-101"}

      own = trunk("partner", 1, caller_id_mode: "own_number", default_caller_id: "+97231111111")
      a = from_phone("100", ctx(routes: [], trunks: [own]))
      assert a.dial =~ "origination_caller_id_number=+97221234567"
      # Refused with it: the same trunk again at once, with the carrier's own number.
      assert a.failed.dial =~ "origination_caller_id_number=+97231111111"
      assert a.failed.failed.op == :reject
    end

    test "the dial string FreeSWITCH keeps for emergency calls while Elixir is down (#57)" do
      own = trunk("partner", 1, caller_id_mode: "own_number", default_caller_id: "+97231111111")
      %{platform: p} = ctx(trunks: [own])
      company = %{tenant_id: "t1", country_code: "972", number: "+97221234567"}

      [first, again] = String.split(Router.emergency_dial(p, company, "100"), "|")
      assert first =~ "origination_caller_id_number=+97221234567"
      assert first =~ "sip_h_X-QPBX-Tenant=t1" and first =~ "sofia/qpbx/100@"
      assert again =~ "origination_caller_id_number=+97231111111"
      # No number of its own: the carrier's only; another country: none.
      refute Router.emergency_dial(p, %{company | number: nil}, "100") =~ "|"
      assert Router.emergency_dial(p, %{company | country_code: "1"}, "100") == nil
    end

    test "the tenant's own number stays inside" do
      a = from_phone("02-123-4567", ctx())
      assert a.dial =~ "102-desk@"
    end
  end

  describe "time conditions" do
    defp office(opts \\ []) do
      struct(
        QPBX.Core.TimeCondition,
        Keyword.merge(
          [
            id: "tc-office",
            code: 1,
            use_holidays: true,
            override: nil,
            rules: [
              %QPBX.Core.TimeCondition.Rule{days: [7, 1, 2, 3, 4], from: "09:00", to: "17:00"}
            ],
            open_type: "extension",
            open_id: "ext-102",
            closed_type: "voicemail",
            closed_id: "ext-102"
          ],
          opts
        )
      )
    end

    defp inbound(ctx, number \\ "+97221234567") do
      {:tenant_needed, "t1", did, caller} =
        Router.plan(
          %{
            source: :trunk,
            trunk_id: "partner",
            destination: number,
            caller: "0501234567"
          },
          ctx
        )

      Router.plan_did(did, caller, ctx)
    end

    test "a call back after an emergency call rings its extension first, past do not disturb (#57)" do
      busy = ext("101", dnd: true, forward_always: "102")
      c = ctx(extensions: [busy, ext("102")])
      a = inbound(Map.put(c, :callback_ext, "ext-101"))
      assert a.dial =~ "101-desk@" and a.ext_id == "ext-101"
      assert %{type: "emergency_callback", number: "101"} in a.via
      # Not answered: the number's own route (here its extension 102).
      assert a.no_answer.dial =~ "102-desk@"
      # Without one, as before.
      refute inbound(c).dial =~ "101-desk@"
    end

    defp tc_ctx(tc, now, opts \\ []),
      do:
        ctx(
          Keyword.merge(
            [
              time_conditions: [tc],
              now: DateTime.from_naive!(now, "Etc/UTC"),
              dids: [
                did("+97221234567", destination_type: "time_condition", destination_id: tc.id)
              ]
            ],
            opts
          )
        )

    test "a number through a condition: open rings 102, closed goes to its voicemail" do
      # Sunday 09:30 and 18:30 in Jerusalem.
      assert %{op: :dial, ext_id: "ext-102"} = inbound(tc_ctx(office(), ~N[2026-11-29 07:30:00]))

      assert %{op: :voicemail, ext_id: "ext-102"} =
               inbound(tc_ctx(office(), ~N[2026-11-29 16:30:00]))

      assert %{op: :voicemail} =
               inbound(
                 tc_ctx(office(), ~N[2026-11-29 07:30:00],
                   holidays: [%{starts_on: ~D[2026-11-29], ends_on: ~D[2026-11-29]}]
                 )
               )

      assert %{op: :voicemail} =
               inbound(tc_ctx(office(override: "closed"), ~N[2026-11-29 07:30:00]))

      # What it went through, in order, for the call's path.
      assert [%{type: "number"}, %{type: "time_condition", result: "closed"}] =
               inbound(tc_ctx(office(), ~N[2026-11-29 16:30:00])).via

      # No closed destination: refused.
      assert %{op: :reject} =
               inbound(tc_ctx(office(closed_type: nil, closed_id: nil), ~N[2026-11-29 16:30:00]))
    end

    test "a number to an IVR: the menu op with the caller and the number to show" do
      menu = %QPBX.Core.Ivr{id: "ivr-main", options: []}

      ctx =
        ctx(
          ivrs: [menu],
          dids: [did("+97221234567", destination_type: "ivr", destination_id: "ivr-main")]
        )

      assert %{op: :ivr, ivr: ^menu, hops: _, caller: %{number: _}} = inbound(ctx)
    end

    test "a number with its own hold music: the action carries it; without, nothing" do
      dids = [
        did("+97221234567", destination_type: "hangup", hold_prompt_id: "jazz"),
        did("+97221234568", destination_type: "hangup")
      ]

      assert %{hold_prompt: "jazz", op: :reject} = inbound(ctx(dids: dids))
      refute Map.has_key?(inbound(ctx(dids: dids), "+97221234568"), :hold_prompt)
      # A phone of the company calling that number: the same.
      assert %{hold_prompt: "jazz"} = from_phone("+97221234567", ctx(dids: dids))
    end

    test "a caller in the phonebook: named on the phones' legs and on the action; else not" do
      book = %{names: %{"+972501234567" => "Dana Levi"}, speed_dials: %{}}
      a = inbound(ctx(contacts: book))
      assert %{op: :dial, caller_name: "Dana Levi", dial: dial} = a
      assert dial =~ "origination_caller_id_name=Dana Levi"

      refute Map.has_key?(inbound(ctx()), :caller_name)
    end

    test "a number to an announcement: the announcement op, then its next step decided" do
      a = %QPBX.Core.Announcement{id: "an-1", name: "Moved", next_type: "hangup"}
      none = %QPBX.Core.Announcement{id: "an-2", name: "Closed"}

      ctx =
        ctx(
          announcements: [a, none],
          dids: [
            did("+97221234567", destination_type: "announcement", destination_id: "an-1"),
            did("+97221234568", destination_type: "announcement", destination_id: "an-2"),
            did("+97221234569", destination_type: "announcement", destination_id: "gone")
          ]
        )

      assert %{op: :announcement, announcement: ^a, next: %{op: :reject}} = inbound(ctx)

      assert %{op: :announcement, next: %{op: :reject, cause: "NORMAL_CLEARING"}} =
               inbound(ctx, "+97221234568")

      assert %{op: :reject, cause: "UNALLOCATED_NUMBER"} = inbound(ctx, "+97221234569")
    end

    test "a number to an AI voice agent: its fallback decided; agents in a circle end" do
      a = %QPBX.Core.VoiceAgent{
        id: "va-1",
        name: "Nora",
        fallback_type: "voice_agent",
        fallback_id: "va-1"
      }

      none = %QPBX.Core.VoiceAgent{id: "va-2", name: "Sam"}

      ctx =
        ctx(
          voice_agents: [a, none],
          dids: [
            did("+97221234567", destination_type: "voice_agent", destination_id: "va-1"),
            did("+97221234568", destination_type: "voice_agent", destination_id: "va-2")
          ]
        )

      assert %{op: :voice_agent, agent: ^a, called: "+97221234567"} = first = inbound(ctx)
      last = Enum.find(Stream.iterate(first, & &1.next), &(&1.op == :reject))
      assert last.cause == "NO_ANSWER"

      assert %{op: :voice_agent, next: %{op: :reject, cause: "NO_ANSWER"}} =
               inbound(ctx, "+97221234568")
    end

    test "an AI voice agent transfers to extensions, ring groups and queues only" do
      call = %{source: :trunk, caller: "0501234567", destination: "x"}
      room = %QPBX.Core.Conference{id: "c", number: "700", name: "Room"}
      ctx = ctx(conferences: [room], ring_groups: [group("all", ["101"])])
      assert %{op: :dial, ext_id: "ext-101"} = Router.agent_transfer(call, "101", ctx)
      assert %{op: :dial} = Router.agent_transfer(call, "600", ctx)

      for target <- ["700", "100", "*97", "70", "71", "0501234567", "+972501234567", "", "404"],
          do: assert(nil == Router.agent_transfer(call, target, ctx), target)

      # From a phone: the same, shown its extension.
      phone = %{source: :device, auth_user: "102-desk", destination: "x"}
      assert Router.agent_transfer(phone, "101", ctx).dial =~ "origination_caller_id_number=102"
    end

    test "*28<code> from a phone toggles the condition; an unknown code is unallocated" do
      ctx = ctx(time_conditions: [office()])
      assert %{op: :toggle_time_condition, code: 1} = from_phone("*281", ctx)
      assert %{op: :reject, cause: "UNALLOCATED_NUMBER"} = from_phone("*282", ctx)
      assert %{op: :reject, cause: "UNALLOCATED_NUMBER"} = from_phone("*28x", ctx)
    end
  end

  describe "call parking" do
    test "a transfer to 70 parks in the first free slot, to 72 in that slot; dialling 72 takes it" do
      call = %{source: :device, auth_user: "101-desk", destination: "102"}
      assert %{op: :park, slot: nil, slots: ["71" | _]} = Router.transfer(call, "70", ctx())
      assert %{op: :park, slot: "72"} = Router.transfer(call, "72", ctx())
      assert %{op: :retrieve, slot: "72"} = from_phone("72")
      # The park number itself is only for transfers; past the last slot is not parking.
      assert %{op: :reject} = from_phone("70")
      refute match?(%{op: :park}, Router.transfer(call, "79", ctx()))
    end

    test "parking off: the numbers are not taken" do
      lot = %QPBX.Core.ParkingLot{enabled: false}
      refute match?(%{op: :retrieve}, from_phone("72", ctx(parking: lot)))
    end
  end

  describe "ring groups" do
    defp group_ctx(g, opts \\ []),
      do:
        ctx(
          Keyword.merge(
            [
              extensions: [ext("101"), ext("102"), ext("103"), ext("104", dnd: true)],
              ring_groups: [g]
            ],
            opts
          )
        )

    test "refused by call admission: the phones alone, else the next step; a forward: as if none" do
      a = from_phone("600", group_ctx(group("all", ["102", "+972501234567"])))
      assert a.refused.dial =~ "102-desk@" and not (a.refused.dial =~ "+972501234567")
      assert a.refused.trunk_call == nil

      a = from_phone("600", group_ctx(group("sequential", ["+972501234567", "102"])))
      assert a.refused.dial =~ "102-desk@"
      refute Map.has_key?(from_phone("600", group_ctx(group("all", ["102"]))), :refused)

      e = ext("102", follow_me_enabled: true, follow_me_numbers: ["103", "+972501234567"])
      a = walk(from_phone("102", ctx(extensions: [ext("101"), e, ext("103")])), [:no_answer])
      assert a.refused.dial =~ "103-desk@" and not (a.refused.dial =~ "+972501234567")

      e = ext("102", forward_no_answer: "+972501234567")
      a = walk(from_phone("102", ctx(extensions: [ext("101"), e])), [:no_answer])
      assert a.trunk_call.e164 == "+972501234567" and a.refused.op == :voicemail
    end

    test "ring all: every member's phones at once for the group's time; an outside member through a trunk" do
      g = group("all", ["102", "103", "+972501234567"])
      a = from_phone("600", group_ctx(g))
      assert %{op: :dial, timeout: 15, trunk_call: %{e164: "+972501234567"}} = a
      assert a.dial =~ "102-desk@" and a.dial =~ "103-desk@"
      assert a.dial =~ "sofia/qpbx/+972501234567@"
      carrier_leg_like_a_direct_call(a.dial)
      assert %{op: :reject, cause: "NO_ANSWER"} = a.no_answer
      # The extensions rung, by number (the answering one's recording rule applies).
      assert a.ring_exts == %{"102" => "ext-102", "103" => "ext-103"}
      assert [%{type: "ring_group", name: _}] = a.via
    end

    test "music while it rings: the group's own steps play it, not where nobody answers goes" do
      g =
        group("sequential", ["102", "103"],
          caller_hears: "music",
          no_answer_type: "extension",
          no_answer_id: "ext-101"
        )

      a = from_phone("600", group_ctx(g))
      assert a.music and walk(a, [:no_answer]).music
      refute Map.get(walk(a, [:no_answer, :no_answer]), :music)
      refute from_phone("600", group_ctx(group("all", ["102"]))).music
    end

    test "members whose mobile app wakes by push are named on the group's step" do
      g = group("all", ["102", "103"])
      ctx = group_ctx(g, extensions: [ext("101"), ext("102", push_wake: true), ext("103")])
      assert from_phone("600", ctx).push_members == [%{ext_id: "ext-102", number: "102"}]
      assert from_phone("600", group_ctx(g)).push_members == []
    end

    test "one after another: each member in order, then where nobody answers goes" do
      g =
        group("sequential", ["102", "103"],
          no_answer_type: "voicemail",
          no_answer_id: "ext-102"
        )

      a = from_phone("600", group_ctx(g))
      assert a.dial =~ "102-desk@" and not (a.dial =~ "103-desk@")
      assert walk(a, [:no_answer]).dial =~ "103-desk@"
      assert walk(a, [:no_answer]).timeout == 15
      assert walk(a, [:busy]).dial =~ "103-desk@"
      assert %{op: :voicemail, ext_id: "ext-102"} = walk(a, [:no_answer, :no_answer])
    end

    test "a member's own ring time wins, one after another" do
      g = %{
        group("sequential", ["102", "103"])
        | members: [
            %RingGroup.Member{type: "extension", extension_id: "ext-102", ring_seconds: 7},
            %RingGroup.Member{type: "extension", extension_id: "ext-103"}
          ]
      }

      a = from_phone("600", group_ctx(g))
      assert a.timeout == 7
      assert walk(a, [:no_answer]).timeout == 15
    end

    test "round robin starts with the next member each call" do
      g = group("round_robin", ["101", "102", "103"], id: "rg-#{System.unique_integer()}")
      firsts = for _ <- 1..4, do: from_phone("600", group_ctx(g)).dial

      assert Enum.map(firsts, &Regex.run(~r/(10\d)-desk@/, &1, capture: :all_but_first)) ==
               [["101"], ["102"], ["103"], ["101"]]
    end

    test "members on do not disturb, gone or without phones are skipped; none left: no answer" do
      g = group("all", ["104", "999", "103"])
      a = from_phone("600", group_ctx(g))
      assert a.dial =~ "103-desk@" and not (a.dial =~ "104-desk@")

      empty = group("all", ["104"], no_answer_type: "hangup")
      assert %{op: :reject, cause: "NORMAL_CLEARING"} = from_phone("600", group_ctx(empty))
    end

    test "a number pointed at a ring group rings it" do
      g = group("all", ["102", "103"], id: "rg-sales")
      dids = [did("+97221234567", destination_type: "ring_group", destination_id: "rg-sales")]

      a =
        case Router.plan(
               %{
                 source: :trunk,
                 trunk_id: "partner",
                 destination: "+97221234567",
                 caller: "0501234567"
               },
               group_ctx(g, dids: dids)
             ) do
          {:tenant_needed, "t1", did, caller} ->
            Router.plan_did(did, caller, group_ctx(g, dids: dids))
        end

      assert a.dial =~ "102-desk@" and a.dial =~ "103-desk@"
    end
  end

  describe "conference rooms" do
    test "a phone dialling a room's number, and a number pointed at a room, join it" do
      room = %QPBX.Core.Conference{id: "room-1", name: "Board", number: "700"}

      assert %{op: :conference, room: ^room} = from_phone("700", ctx(conferences: [room]))

      dids = [did("+97221234567", destination_type: "conference", destination_id: "room-1")]
      c = ctx(conferences: [room], dids: dids)

      {:tenant_needed, "t1", d, caller} =
        Router.plan(
          %{
            source: :trunk,
            trunk_id: "partner",
            destination: "+97221234567",
            caller: "0501234567"
          },
          c
        )

      assert %{op: :conference, room: ^room} = Router.plan_did(d, caller, c)
    end
  end

  describe "carrier to a number" do
    defp from_carrier(dest, ctx, trunk_id \\ "partner", caller \\ "0501234567") do
      case Router.plan(
             %{source: :trunk, trunk_id: trunk_id, destination: dest, caller: caller},
             ctx
           ) do
        {:tenant_needed, "t1", did, caller} -> Router.plan_did(did, caller, ctx)
        other -> other
      end
    end

    test "the number in any form reaches its extension; the caller shown nationally" do
      # Also national without its 0, as some carriers send it.
      for dest <- ["+97221234567", "97221234567", "021234567", "21234567"] do
        a = from_carrier(dest, ctx())
        assert a.dial =~ "102-desk@", dest
        # Nothing changed about the phone: the dial is the same at the dial.
        assert Router.refresh_device_legs(a.dial) == a.dial
        assert a.dial =~ "origination_caller_id_number=0501234567"
      end
    end

    test "a backup number routes like its main number" do
      dids = [
        did("+97221234567", destination_type: "extension", destination_id: "ext-102"),
        did("+97231234567", alias_of_id: "did-+97221234567")
      ]

      assert from_carrier("+97231234567", ctx(dids: dids)).dial =~ "102-desk@"
    end

    test "an external destination goes out showing the called number" do
      dids = [
        did("+97221234567", destination_type: "external", destination_number: "+972507777777")
      ]

      a = from_carrier("+97221234567", ctx(dids: dids))

      assert a.dial =~ "sofia/qpbx/+972507777777@127.0.0.1:5060" and
               a.dial =~ "origination_caller_id_number=+97221234567"
    end

    test "a number straight to an extension's voicemail, or hung up" do
      # As the cache holds them: %Did{} structs, not plain maps.
      vm = [
        struct(
          QPBX.Core.Did,
          Map.new(did("+97221234567", destination_type: "voicemail", destination_id: "ext-102"))
        )
      ]

      assert %{op: :voicemail, ext_id: "ext-102", reason: :unavailable} =
               from_carrier("+97221234567", ctx(dids: vm))

      off = [did("+97221234567", destination_type: "hangup")]

      assert %{op: :reject, cause: "NORMAL_CLEARING"} =
               from_carrier("+97221234567", ctx(dids: off))

      gone = [did("+97221234567", destination_type: "voicemail", destination_id: "ext-gone")]

      assert %{op: :reject, cause: "UNALLOCATED_NUMBER"} =
               from_carrier("+97221234567", ctx(dids: gone))
    end

    test "unknown numbers, unassigned numbers, and another tenant's number on a tenant's own trunk are refused" do
      assert %{op: :reject, cause: "UNALLOCATED_NUMBER"} = from_carrier("+97299999999", ctx())
      assert %{op: :reject} = from_carrier("+97221234567", ctx(dids: [did("+97221234567")]))
      ctx = ctx(trunks: [trunk("byoc", 9, tenant_id: "t2")])

      assert %{op: :reject, cause: "UNALLOCATED_NUMBER"} =
               from_carrier("+97221234567", ctx, "byoc")

      assert %{op: :reject} = from_carrier("+97221234567", ctx(), "nope")
    end
  end

  describe "echo test, transfers and redirects" do
    test "*43 is the loopback echo service" do
      a = from_phone("*43", ctx())
      assert %{op: :dial, dial: "loopback/qpbx-echo-en/public/XML"} = a
      assert walk(a, [:failed]).op == :reject
    end

    test "a transfer from a phone's call routes like dialling, with the same caller" do
      call = %{source: :device, auth_user: "101-desk", destination: "102"}
      assert Router.transfer(call, "*43", ctx()).dial =~ "loopback/qpbx-echo"
      a = Router.transfer(call, "102", ctx())
      assert a.dial =~ "102-desk@" and a.dial =~ "origination_caller_id_number=101"
    end

    test "a transferred carrier call stays in the number's tenant, caller shown nationally" do
      call = %{
        source: :trunk,
        trunk_id: "partner",
        destination: "+97221234567",
        caller: "+972501234567"
      }

      a = Router.transfer(call, "101", ctx())
      assert a.dial =~ "101-desk@" and a.dial =~ "origination_caller_id_number=0501234567"
      assert %{op: :reject} = Router.transfer(call, "101", %{ctx() | tenant: nil})
    end
  end

  test "dial strings cannot be broken by names" do
    ctx = ctx(extensions: [ext("101", name: "Evil,}[x]{"), ext("102")])
    a = from_phone("102", ctx)
    assert a.dial =~ "origination_caller_id_name=Evilx,"

    # FreeSWITCH splits a dial string on "|" and ":_:" before it reads the braces.
    ctx = ctx(extensions: [ext("101", name: "A|B:_:sofia/x::_:_::${y}\n"), ext("102")])
    a = from_phone("102", ctx)
    assert a.dial =~ "origination_caller_id_name=ABsofia/x"
    refute a.dial =~ "|" or a.dial =~ ":_:" or a.dial =~ "\n"
  end

  test "fs_text keeps ordinary names and drops what FreeSWITCH reads as structure" do
    alias QPBX.Telephony.Router.Helpers
    assert Helpers.fs_text("Reception – דלפק 2") == "Reception – דלפק 2"
    assert Helpers.fs_text(nil) == ""
    assert Helpers.fs_text("a:_:b|c,d'e\"f\\g\r\nh") == "abcdefgh"
    refute Helpers.fs_text("::_:_::") =~ ":_:"
  end

  describe "dial rules" do
    # Rules as the snapshot carries them (QPBX.Core.DialRules.of/2).
    # Every outside number allowed for everyone (as existing companies were given), then `rules`.
    test "a rule with PINs: the phone placing the call is asked; a forward on its behalf is refused (#88)" do
      pin = %{name: "Dana", hash: Argon2.hash_pwd_salt("4831")}

      c =
        ctx(extensions: [ext("101"), ext("102", forward_always: "0501234567")]) |> with_rules([])

      c = update_in(c, [:tenant, :dial_rules, :tenant], fn [r] -> [Map.put(r, :pins, [pin])] end)

      assert %{op: :dial_pin, rule: %{pins: [^pin]}, then: %{op: :dial} = then} =
               from_phone("0501234567", c)

      assert then.dial =~ "+972501234567"
      # 102 forwards outside: nobody there to type the PIN.
      assert %{op: :reject} = from_phone("102", c)
    end

    defp with_rules(ctx, rules, members \\ %{}) do
      compiled =
        for {type, target, pattern, action} <- [{"tenant", nil, "+.", "allow"} | rules] do
          {:ok, p} =
            QPBX.Core.DialPattern.compile(
              pattern,
              struct(NumberRule, QPBX.Core.number_format_of("IL"))
            )

          %{
            id: pattern,
            name: nil,
            pattern: pattern,
            action: action,
            target_type: type,
            target_id: target,
            compiled: p
          }
        end

      by = fn t ->
        compiled |> Enum.filter(&(&1.target_type == t)) |> Enum.group_by(& &1.target_id)
      end

      put_in(ctx, [:tenant, :dial_rules], %{
        tenant: Enum.filter(compiled, &(&1.target_type == "tenant")),
        groups: by.("group"),
        extensions: by.("extension"),
        members: members
      })
    end

    test "the calling extension's announcement goes with its outside calls only (#29)" do
      hello = Ecto.UUID.generate()
      exts = [ext("101", announce_prompt_id: hello), ext("102", forward_always: "+972501234567")]
      ctx = ctx(extensions: exts)

      assert %{op: :dial, trunk_call: %{announce: ^hello}} = from_phone("0521234567", ctx)
      # Not the forwarded call of an extension it rang: that goes out on 102's behalf.
      assert %{op: :dial, trunk_call: %{announce: nil, notice: nil}} = from_phone("102", ctx)

      # 102's own, kept apart: played only when the call is recorded (#99).
      own = Ecto.UUID.generate()

      for ext <- [
            ext("102", forward_always: "+972501234567", announce_prompt_id: own, devices: []),
            ext("102",
              follow_me_enabled: true,
              follow_me_numbers: ["+972501234567"],
              announce_prompt_id: own,
              devices: []
            )
          ] do
        ctx = ctx(extensions: [ext("101", announce_prompt_id: hello), ext])
        assert %{op: :dial, trunk_call: %{notice: ^own} = meta} = from_phone("102", ctx)
        assert meta[:announce] == nil
      end

      assert %{op: :dial, trunk_call: %{announce: nil}} =
               from_phone("0521234567", ctx(extensions: [ext("101")]))
    end

    test "a blocked number is refused with a message and the rule; allowed ones route" do
      ctx =
        with_rules(ctx(), [
          {"tenant", nil, "+.", "block"},
          {"tenant", nil, "05XXXXXXXX", "allow"}
        ])

      assert %{op: :reject, cause: "OUTGOING_CALL_BARRED", say: _, note: "dial rule: +."} =
               from_phone("031234567", ctx)

      assert %{op: :dial, trunk_call: %{e164: "+972521234567"}} = from_phone("0521234567", ctx)
      # Emergency numbers never reach the rules.
      assert %{op: :dial, trunk_call: %{emergency: true}} = from_phone("100", ctx)
      # Extensions are not numbers outside.
      assert %{op: :dial, ext_id: "ext-102"} = from_phone("102", ctx)
    end

    test "an extension's own rule and its group's come before everyone's" do
      rules = [
        {"tenant", nil, "+.", "block"},
        {"group", "g1", "03XXXXXXX", "allow"},
        {"extension", "ext-101", "0312345XX", "block"}
      ]

      ctx = with_rules(ctx(), rules, %{"ext-101" => "g1"})
      assert %{op: :dial} = from_phone("039999999", ctx)
      assert %{op: :reject, note: "dial rule: 0312345XX"} = from_phone("031234567", ctx)
      assert %{op: :reject} = from_phone("0521234567", ctx)
    end

    test "no rule allows the number: refused" do
      ctx = put_in(ctx(), [:tenant, :dial_rules, :tenant], [])

      assert %{op: :reject, cause: "OUTGOING_CALL_BARRED", note: "dial rule: none allows it"} =
               from_phone("0521234567", ctx)

      # Emergency numbers and extensions never meet the rules.
      assert %{op: :dial} = from_phone("100", ctx)
      refute match?(%{op: :reject}, from_phone("102", ctx))
    end

    test "a rule's name reaches FreeSWITCH without anything that could expand" do
      ctx = with_rules(ctx(), [{"tenant", nil, "+.", "block"}])

      ctx =
        update_in(ctx, [:tenant, :dial_rules, :tenant], fn rules ->
          Enum.map(rules, &%{&1 | name: "${fsctl(shutdown elegant)}\nhupall"})
        end)

      assert %{op: :reject, note: note} = from_phone("0521234567", ctx)
      assert note == "dial rule: fsctl(shutdown elegant)hupall"
    end

    test "forwarding cannot get round them: a blocked forward is not taken" do
      exts = [ext("101"), ext("102", forward_always: "+441234567890")]
      ctx = with_rules(ctx(extensions: exts), [{"extension", "ext-102", "00.", "block"}])
      # 102's own rules decide its forward, whoever calls: the call goes on as if none.
      assert %{op: :reject, cause: "NO_ROUTE_DESTINATION"} = from_phone("102", ctx)
      refute Map.has_key?(from_phone("102", ctx), :say)

      exts = [ext("101"), ext("102", forward_no_answer: "+441234567890")]
      ctx = with_rules(ctx(extensions: exts), [{"extension", "ext-102", "00.", "block"}])
      assert %{op: :voicemail} = walk(from_phone("102", ctx), [:no_answer])
    end

    test "each carrier leg has its own number's class for billing, a phone's none" do
      group = group("all", ["102", "+972501234567", "+97221234567"])
      ctx = put_in(ctx(ring_groups: [group]), [:platform, :classes], %{"+97250" => "mobile"})
      a = from_phone("600", ctx)
      class = &List.last(Regex.run(~r/\[([^\]]*)\]sofia\/qpbx\/#{&1}/, a.dial))

      assert class.("\\+972501234567") =~ "qpbx_class=mobile"
      assert class.("\\+97221234567") =~ "qpbx_class=local"
      refute class.("102") =~ "qpbx_class"
    end

    test "follow-me rings only the numbers allowed" do
      exts = [
        ext("101"),
        ext("102", follow_me_enabled: true, follow_me_numbers: ["+441234567890", "+972521234567"])
      ]

      ctx = with_rules(ctx(extensions: exts), [{"extension", "ext-102", "00.", "block"}])
      a = walk(from_phone("102", ctx), [:no_answer])
      assert a.dial =~ "+972521234567" and not (a.dial =~ "+441234567890")
      assert %{e164: "+972521234567"} = a.trunk_call
    end

    test "a ring group (the tenant's routing) follows everyone's rules, not the caller's" do
      ctx =
        ctx(ring_groups: [group("all", ["+972521234567", "+441234567890"])])
        |> with_rules([{"extension", "ext-101", "+.", "block"}, {"tenant", nil, "00.", "block"}])

      a = from_phone("600", ctx)
      assert a.dial =~ "+972521234567" and not (a.dial =~ "+441234567890")
    end
  end

  # An outside number rung among others gets what a direct outside call gets: only the
  # trunk's codecs, and the number as the caller's name (never an internal name).
  defp carrier_leg_like_a_direct_call(dial) do
    [_, vars] = Regex.run(~r/\[([^\]]*)\]sofia\/qpbx\/\+972501234567@/, dial)
    assert vars =~ "absolute_codec_string=^^:PCMA:PCMU"
    [_, number] = Regex.run(~r/origination_caller_id_number=([^,\]]+)/, vars)
    assert vars =~ "origination_caller_id_name=#{number}"
  end
end
