defmodule QPBX.Telephony.VoiceAgentsTest do
  @moduledoc """
  AI voice agents (#68): the address checked when saved and before every call (inside addresses,
  the certificate's name and authority), the dial, and where an agent may send its caller.
  """
  # Changes the installation's outbound settings.
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.{Core, Telephony}
  alias QPBX.Core.VoiceAgent
  alias QPBX.Telephony.Call.Routing
  alias QPBX.Telephony.VoiceAgents

  @actor {:system, "test"}
  @next %{op: :reject, cause: "NO_ANSWER"}

  setup do
    old = Application.get_env(:qpbx, QPBX.Integrations)
    on_exit(fn -> Application.put_env(:qpbx, QPBX.Integrations, old || []) end)
    %{s: Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))}
  end

  defp outbound(opts) do
    resolver = fn
      "inside.example.com" -> [{10, 0, 0, 5}]
      "gone.example.com" -> []
      _ -> [{127, 0, 0, 1}]
    end

    settings = Keyword.merge([resolver: resolver, allow_cidrs: ["127.0.0.1"]], opts)
    Application.put_env(:qpbx, QPBX.Integrations, settings)
  end

  # A TLS server whose certificate is for `agent.example.com`: its port and its authority's file.
  defp tls_server(dir) do
    k = [key: {:namedCurve, :secp256r1}, digest: :sha256]
    san = {:Extension, {2, 5, 29, 17}, false, [dNSName: ~c"agent.example.com"]}

    %{server_config: server, client_config: client} =
      :public_key.pkix_test_data(%{
        server_chain: %{root: k, intermediates: [], peer: k ++ [extensions: [san]]},
        client_chain: %{root: k, intermediates: [], peer: k}
      })

    {:ok, listen} = :ssl.listen(0, server ++ [ip: {127, 0, 0, 1}, reuseaddr: true])
    {:ok, {_, port}} = :ssl.sockname(listen)

    start_supervised!(
      {Task,
       fn ->
         for _ <- Stream.cycle([1]) do
           with {:ok, socket} <- :ssl.transport_accept(listen), do: :ssl.handshake(socket, 2_000)
         end
       end}
    )

    ca = Path.join(dir, "ca.pem")
    pem = for der <- client[:cacerts], do: {:Certificate, der, :not_encrypted}
    File.write!(ca, :public_key.pem_encode(pem))
    {port, ca}
  end

  defp agent(fields), do: struct!(%VoiceAgent{name: "Nora", sip_user: "acme"}, fields)

  defp dial(agent, caller \\ %{number: "101", name: "A", external: nil}) do
    action = %{
      op: :voice_agent,
      agent: agent,
      caller: caller,
      called: "+97221234567",
      next: @next
    }

    VoiceAgents.dial(action, %{uuid: "call-1", destination: "600"})
  end

  test "saving one refuses an inside address and a host that does not resolve", %{s: s} do
    outbound([])
    attrs = %{"name" => "Nora", "sip_user" => "acme", "host" => "agent.example.com"}
    assert {:ok, a} = Telephony.create_voice_agent(s, attrs, @actor)

    for {host, words} <- [
          {"inside.example.com", "points to an internal address"},
          {"gone.example.com", "has a host name that does not resolve"}
        ] do
      assert {:error, cs} = Telephony.create_voice_agent(s, %{attrs | "host" => host}, @actor)
      assert errors_on(cs)[:host] == [words]
      assert {:error, _} = Telephony.update_voice_agent(s, a, %{host: host}, @actor)
    end

    # An unchanged host is not looked up again: the rest can be changed while DNS is down.
    Application.put_env(:qpbx, QPBX.Integrations, resolver: fn _ -> [] end)

    assert {:ok, %{answer_seconds: 20}} =
             Telephony.update_voice_agent(s, a, %{answer_seconds: 20}, @actor)
  end

  @tag :tmp_dir
  test "a call is dialled only to a server with a certificate for its name", %{tmp_dir: dir} do
    {port, ca} = tls_server(dir)
    outbound(ca_file: ca)
    a = agent(host: "agent.example.com", port: port, username: "u", password: "p@ss")

    assert {:ok, %{op: :dial, dial: dial, timeout: 15, busy: @next, no_answer: @next} = action} =
             dial(a)

    assert action.failed == @next
    assert dial =~ "]sofia/qpbx/acme@agent.example.com:#{port}"
    # The address checked, not the name, is where Kamailio sends it.
    assert dial =~ "sip_h_X-QPBX-Agent=tls;127.0.0.1;#{port};agent.example.com"
    assert dial =~ "rtp_secure_media=mandatory"

    # The login goes apart from what FreeSWITCH logs, and the app's own logs hide the password.
    assert VoiceAgents.login(action) ==
             "%\x01[export_vars=${export_vars},sip_auth_username,sip_auth_password" <>
               "\x01sip_auth_username=u\x01sip_auth_password=p@ss]"

    refute inspect(action, limit: :infinity, printable_limit: :infinity) =~ "p@ss"
    assert VoiceAgents.login(%{op: :dial, dial: dial}) == ""
    assert dial =~ "sip_h_X-Called-Number=+97221234567" and dial =~ "sip_h_X-Call-ID=call-1"
    # Not taken for a phone's leg when it is dialled.
    assert QPBX.Telephony.Router.refresh_device_legs(dial) == dial

    # A certificate for another name, then one from an unknown authority.
    assert {:error, {:certificate, _}} = dial(%{a | host: "other.example.com"})
    outbound([])
    assert {:error, {:certificate, _}} = dial(a)
  end

  test "an inside address is refused at the call too; nothing listening is an error" do
    outbound([])
    assert {:error, {:blocked_address, "10.0.0.5"}} = dial(agent(host: "inside.example.com"))
    assert {:error, :econnrefused} = dial(agent(host: "agent.example.com", port: 1))

    Application.put_env(:qpbx, QPBX.Integrations,
      resolver: fn _ -> [{0x2606, 0, 0, 0, 0, 0, 0, 1}] end
    )

    assert {:error, :no_ipv4_address} = dial(agent(host: "agent.example.com"))
  end

  test "the caller's number: whole for a carrier's, an extension's own, never a hidden one" do
    outbound([])
    a = agent(host: "agent.example.com", transport: "udp", srtp: false)
    number = fn caller -> a |> dial(caller) |> elem(1) |> Map.fetch!(:dial) end
    shown = %{number: "050-123", name: nil, external: nil, inbound: "+972501234567"}

    assert number.(shown) =~ "origination_caller_id_number=+972501234567"
    assert number.(%{shown | inbound: :private}) =~ "origination_caller_id_number=anonymous"
    refute number.(%{shown | inbound: :private}) =~ "050-123"
    plain = number.(%{number: "101", name: "A", external: nil})
    assert plain =~ "origination_caller_id_number=101"
    assert plain =~ "sip_h_X-QPBX-Agent=udp;127.0.0.1;5060;agent.example.com"
    refute plain =~ "rtp_secure_media" or plain =~ "sip_auth"
  end

  test "an agent's own transfer reaches an extension, never outside; the portal's has no limit",
       %{
         s: s
       } do
    {:ok, _} = Core.create_extension(s, %{number: "101", name: "A"}, @actor)
    {:ok, _} = Core.create_extension(s, %{number: "102", name: "B"}, @actor)
    login = List.first(Core.list_extensions(s)).number

    state = %{
      tenant_id: s.tenant_id,
      call: %{uuid: "c", source: :trunk, caller: "0501234567", destination: login},
      action: %{op: :dial, voice_agent: "Nora", no_answer: @next}
    }

    refer = %{"variable_sip_refer_to" => "<sip:x@y>"}
    refute match?(%{op: :note}, Routing.transferred(state, "101", refer))

    for target <- ["0501234567", "+972501234567", "100", "*97", "999"] do
      assert %{op: :note, note: "Nora may not transfer to " <> ^target, next: @next} =
               Routing.transferred(state, target, refer)
    end

    refute match?(%{op: :note}, Routing.transferred(state, "0501234567", %{}))
  end
end
