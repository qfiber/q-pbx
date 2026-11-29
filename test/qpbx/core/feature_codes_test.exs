defmodule QPBX.Core.FeatureCodesTest do
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.Core

  @actor {:system, "test"}

  test "defaults, a tenant's own codes, back to the default; another tenant unaffected" do
    s = Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))
    other = Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))
    assert %{"dnd_on" => "*78", "pickup" => "**"} = Core.feature_codes(s)

    assert {:ok, %{"dnd_on" => "*21"}} = Core.save_feature_codes(s, %{"dnd_on" => "*21"}, @actor)
    assert %{"dnd_on" => "*21", "dnd_off" => "*79"} = Core.feature_codes(s)
    assert %{"dnd_on" => "*78"} = Core.feature_codes(other)

    assert {:ok, %{"dnd_on" => "*78"}} = Core.save_feature_codes(s, %{"dnd_on" => ""}, @actor)
  end

  test "malformed codes and codes that begin one another are refused" do
    s = Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))
    assert {:error, %{"dnd_on" => _}} = Core.save_feature_codes(s, %{"dnd_on" => "78"}, @actor)

    assert {:error, %{"dnd_on" => {"clashes with %{code}", [code: "*7" <> _]}} = only} =
             Core.save_feature_codes(s, %{"dnd_on" => "*7"}, @actor)

    assert map_size(only) == 1

    assert {:error, errors} = Core.save_feature_codes(s, %{"dnd_on" => "*97"}, @actor)
    assert {"clashes with %{code}", _} = errors["dnd_on"]
  end
end
