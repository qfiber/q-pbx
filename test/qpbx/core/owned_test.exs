defmodule QPBX.Core.OwnedTest do
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Core.{Extension, Owned}

  test "a row is owned only by its tenant; a bad or unknown id is nobody's" do
    t = tenant_fixture()
    other = tenant_fixture()
    scope = Core.scope_for(user_fixture(t, "tenant_admin"))
    {:ok, ext} = Core.create_extension(scope, %{number: "101", name: "A"}, {:system, "test"})

    assert Owned.owned?(Extension, t.id, ext.id)
    refute Owned.owned?(Extension, other.id, ext.id)
    refute Owned.owned?(Extension, t.id, Ecto.UUID.generate())
    refute Owned.owned?(Extension, t.id, "not-an-id")

    cs = Ecto.Changeset.change({%{ext_id: nil}, %{ext_id: :binary_id}}, %{ext_id: ext.id})
    assert Owned.validate(cs, :ext_id, Extension, t.id).valid?

    assert %{errors: [ext_id: {"is not this organization's", []}]} =
             Owned.validate(cs, :ext_id, Extension, other.id)
  end
end
