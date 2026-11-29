defmodule QPBX.Core.RecordingPoliciesTest do
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.Core

  @actor {:system, "test"}

  test "the company's rule, an extension's and a route's own; back to the company's" do
    s = Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))
    {:ok, ext} = Core.create_extension(s, %{number: "101", name: "A"}, @actor)
    assert %{tenant: "never", extensions: %{}, routes: %{}} = Core.recording_policies(s)

    assert {:ok, %{tenant: "always"}} =
             Core.set_recording_policy(s, "tenant", nil, "always", @actor)

    assert {:ok, p} = Core.set_recording_policy(s, "extension", ext.id, "never", @actor)
    assert p.extensions[ext.id] == "never"

    assert {:ok, %{extensions: e}} =
             Core.set_recording_policy(s, "extension", ext.id, nil, @actor)

    assert e == %{}

    assert {:error, _} = Core.set_recording_policy(s, "tenant", nil, nil, @actor)
    assert {:error, _} = Core.set_recording_policy(s, "tenant", nil, "sometimes", @actor)

    assert {:error, :not_found} =
             Core.set_recording_policy(s, "extension", "nope", "always", @actor)

    other = Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))
    {:ok, foreign} = Core.create_extension(other, %{number: "101", name: "X"}, @actor)

    assert {:error, :not_found} =
             Core.set_recording_policy(s, "extension", foreign.id, "always", @actor)
  end

  test "the most specific rule applies: called extension, calling one, route, company" do
    p = %{
      tenant: "never",
      extensions: %{"a" => "always", "b" => "on_demand"},
      routes: %{"r" => "always"}
    }

    assert Core.recording_mode_for(p, "a", "b", "r") == "always"
    assert Core.recording_mode_for(p, "x", "b", "r") == "on_demand"
    assert Core.recording_mode_for(p, nil, nil, "r") == "always"
    assert Core.recording_mode_for(p, nil, nil, nil) == "never"
  end
end
