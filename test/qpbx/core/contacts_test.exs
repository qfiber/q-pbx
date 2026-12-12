defmodule QPBX.Core.ContactsTest do
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Core.Contacts

  @actor {:system, "test"}

  setup do
    tenant = tenant_fixture()
    %{tenant: tenant, scope: Core.scope_for(user_fixture(tenant, "tenant_admin"))}
  end

  test "a contact with numbers and a speed dial; audited; changed and removed", %{scope: s} do
    {:ok, c} =
      Core.create_contact(
        s,
        %{
          name: "Dana Levi",
          company: "Acme",
          numbers: ["+972501234567", "", "+97231234567"],
          speed_dial: "55"
        },
        @actor
      )

    assert c.numbers == ["+972501234567", "+97231234567"]
    assert [%{name: "Dana Levi"}] = Core.list_contacts(s)

    assert "contact.create" in for(
             e <- Core.list_audit_logs(tenant_id: s.tenant_id),
             do: e.action
           )

    assert %{names: %{"+97231234567" => "Dana Levi"}, speed_dials: %{"55" => "+972501234567"}} =
             Contacts.of(s.tenant_id)

    {:ok, c} = Core.update_contact(s, c, %{speed_dial: nil}, @actor)
    assert Contacts.of(s.tenant_id).speed_dials == %{}
    {:ok, _} = Core.delete_contact(s, c, @actor)
    assert Core.list_contacts(s) == []
  end

  test "numbers must be E.164, at most five; a name is needed", %{scope: s} do
    {:error, cs} = Core.create_contact(s, %{numbers: ["0501234567"]}, @actor)
    assert errors_on(cs)[:numbers]
    assert errors_on(cs)[:name]

    many = for n <- 1..6, do: "+97250123456#{n}"
    {:error, cs} = Core.create_contact(s, %{name: "X", numbers: many}, @actor)
    assert errors_on(cs)[:numbers]
  end

  test "a speed dial shares the extensions' numbers, both ways", %{scope: s} do
    {:ok, _} = Core.create_extension(s, %{number: "101", name: "A"}, @actor)
    {:error, cs} = Core.create_contact(s, %{name: "X", speed_dial: "101"}, @actor)
    assert "is already in use" in errors_on(cs).speed_dial

    {:ok, _} = Core.create_contact(s, %{name: "Y", speed_dial: "55"}, @actor)
    {:error, cs} = Core.create_contact(s, %{name: "Z", speed_dial: "55"}, @actor)
    assert errors_on(cs)[:speed_dial]
    {:error, cs} = Core.create_extension(s, %{number: "55", name: "B"}, @actor)
    assert "is already in use" in errors_on(cs).number
  end

  test "another tenant's contacts are not seen", %{scope: s} do
    other = Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))
    {:ok, c} = Core.create_contact(other, %{name: "Theirs"}, @actor)
    assert Core.list_contacts(s) == []
    assert_raise Ecto.NoResultsError, fn -> Core.get_contact!(s, c.id) end
  end
end
