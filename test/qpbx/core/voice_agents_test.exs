defmodule QPBX.Core.VoiceAgentsTest do
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.Core

  @actor {:system, "test"}
  @attrs %{name: "Nora", sip_user: "proj_1", host: " SIP.Example.com "}

  setup do
    %{s: Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))}
  end

  test "safe unless told otherwise; the password encrypted, kept when empty, not in the audit log",
       %{
         s: s
       } do
    attrs = Map.merge(@attrs, %{username: "u", password: "s3cret-word"})
    assert {:ok, a} = Core.create_voice_agent(s, attrs, @actor)
    assert %{host: "sip.example.com", transport: "tls", srtp: true, port: nil} = a
    assert Core.VoiceAgent.port(a) == 5061
    assert Core.VoiceAgent.port(%{a | transport: "udp"}) == 5060

    %{rows: [[stored]]} = Repo.query!("select password from voice_agents")
    refute stored =~ "s3cret-word"

    assert {:ok, a} = Core.update_voice_agent(s, a, %{"name" => "N", "password" => ""}, @actor)
    assert Core.get_voice_agent!(s, a.id).password == "s3cret-word"
    refute inspect(Core.list_audit_logs(tenant_id: s.tenant_id)) =~ "s3cret-word"

    # No username, no login.
    assert {:ok, %{password: nil}} = Core.update_voice_agent(s, a, %{"username" => ""}, @actor)
    assert {:ok, _} = Core.delete_voice_agent(s, a, @actor)
    assert [] = Core.list_voice_agents(s)
  end

  test "what would break the call, or the certificate's check, is refused", %{s: s} do
    for {field, value, attrs} <- [
          {:host, "localhost", %{}},
          {:host, "a.example.com;x", %{}},
          {:host, "2001:db8::1", %{transport: "udp"}},
          {:host, "203.0.113.9", %{}},
          {:sip_user, "a@b", %{}},
          {:sip_user, "a]b", %{}},
          {:password, "a,b", %{username: "u"}},
          {:password, "${x}", %{username: "u"}},
          {:transport, "ws", %{}},
          {:answer_seconds, 600, %{}}
        ] do
      attrs = @attrs |> Map.merge(attrs) |> Map.put(field, value)
      assert {:error, cs} = Core.create_voice_agent(s, attrs, @actor)
      assert errors_on(cs)[field], "#{field} #{value}"
    end

    assert {:ok, _} =
             Core.create_voice_agent(
               s,
               %{@attrs | host: "203.0.113.9"} |> Map.put(:transport, "udp"),
               @actor
             )
  end

  test "a destination, within the company only", %{s: s} do
    other = Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))
    {:ok, theirs} = Core.create_voice_agent(other, @attrs, @actor)
    to = &Map.merge(@attrs, %{fallback_type: "voice_agent", fallback_id: &1})
    assert {:error, cs} = Core.create_voice_agent(s, to.(theirs.id), @actor)
    assert errors_on(cs)[:fallback_id]
    assert [] = Core.list_voice_agents(s)
    {:ok, ours} = Core.create_voice_agent(s, %{@attrs | name: "First"}, @actor)

    assert {:ok, %{fallback_type: "voice_agent"}} =
             Core.create_voice_agent(s, to.(ours.id), @actor)
  end
end
