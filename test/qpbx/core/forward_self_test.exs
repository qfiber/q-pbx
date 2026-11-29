defmodule QPBX.Core.ForwardSelfTest do
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.Core

  test "an extension never forwards to itself (a loop until the call drops)" do
    s = Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))
    {:ok, ext} = Core.create_extension(s, %{number: "202", name: "Desk"}, {:system, "t"})

    for f <- ~w(forward_always forward_busy forward_no_answer)a do
      assert {:error, cs} = Core.update_extension(s, ext, %{f => "202"}, {:system, "t"})
      assert "cannot be the extension itself" in errors_on(cs)[f]
    end

    assert {:ok, %{forward_always: "201"}} =
             Core.update_extension(s, ext, %{forward_always: "201"}, {:system, "t"})
  end
end
