defmodule QPBX.Core.DirectoryAccountsTest do
  @moduledoc "In a cell: accounts that are on its directory (`QPBX.Core.DirectoryAccounts`)."
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.{Core, Repo}
  alias QPBX.Core.{AuditLog, PlatformAdmin, Reseller, ResellerAdmin, UserSession}

  @actor {:system, "t"}

  defp person(fields \\ %{}) do
    Map.merge(
      %{
        pass: Ecto.UUID.generate(),
        kind: "platform_admin",
        id: Ecto.UUID.generate(),
        email: "ann#{unique()}@example.com",
        name: "Ann",
        locale: "ar",
        reseller_id: nil
      },
      fields
    )
  end

  test "the first entry makes the account, a later one brings it up to date" do
    person = person()
    assert {:ok, account, token, session} = Core.enter(person, %{ip: "192.0.2.1"})

    assert %PlatformAdmin{from_directory: true, hashed_password: nil, name: "Ann", locale: "ar"} =
             account

    assert account.id == person.id
    refute Core.two_factor?(account)
    assert session.directory_pass_id == person.pass
    assert {:ok, %{id: id}, _} = Core.fetch_session(token)
    assert id == person.id

    assert [%{changes: %{"method" => "directory", "ip" => "192.0.2.1"}}] =
             Repo.all(
               from a in AuditLog, where: a.action == "account.login" and a.target_id == ^id
             )

    changed = %{person | name: "Ann B", email: "b#{person.email}", locale: "xx"}
    assert {:ok, %{name: "Ann B", locale: "en"}, _, _} = Core.enter(changed, %{})
    assert %{email: email, from_directory: true} = Core.get_platform_admin(id)
    assert email == changed.email
  end

  test "an admin of the cell with the same email stays another account" do
    own = platform_admin_fixture()
    person = person(%{email: String.upcase(to_string(own.email))})
    assert {:ok, account, _, _} = Core.enter(person, %{})
    refute account.id == own.id
    kept = Core.get_platform_admin(own.id)

    assert {kept.name, kept.hashed_password, kept.from_directory} ==
             {own.name, own.hashed_password, false}

    # The cell's own is the one that signs in, and the one the command line means.
    assert {:ok, %{id: id}} = Core.authenticate_platform_admin(own.email, password())
    assert id == own.id
    assert Core.find_account_by_email(own.email).id == own.id
    assert Core.find_account_by_email(own.email, :platform_admin).id == own.id

    # And the other way round: the directory's was here first.
    later = person()
    {:ok, _, _, _} = Core.enter(later, %{})

    assert {:ok, %{from_directory: false}} =
             Core.create_platform_admin(%{name: "O", email: later.email}, @actor)

    assert {:error, cs} = Core.create_platform_admin(%{name: "O", email: later.email}, @actor)
    assert errors_on(cs).email != []
  end

  test "an own user is found before a directory's admin with their email" do
    user = user_fixture()
    {:ok, _, _, _} = Core.enter(person(%{email: user.email}), %{})
    assert Core.find_account_by_email(user.email).id == user.id
  end

  test "an id that is one of the cell's own accounts is refused and changes nothing" do
    own = platform_admin_fixture()
    assert Core.enter(person(%{id: own.id}), %{}) == {:error, :own_account}
    assert Core.get_platform_admin(own.id).name == own.name
    refute Repo.get_by(UserSession, account_id: own.id)
  end

  test "a reseller's admin needs the reseller here, and not suspended" do
    {reseller, _} = reseller_admin_fixture()
    person = person(%{kind: "reseller_admin", reseller_id: reseller.id})
    assert {:ok, %ResellerAdmin{from_directory: true} = admin, token, _} = Core.enter(person, %{})
    assert admin.reseller_id == reseller.id
    assert {:ok, _, _} = Core.fetch_session(token)

    unknown = person(%{kind: "reseller_admin", reseller_id: Ecto.UUID.generate()})
    assert Core.enter(unknown, %{}) == {:error, :no_reseller}

    Repo.update_all(where(Reseller, id: ^reseller.id),
      set: [suspended_at: DateTime.utc_now(:second)]
    )

    assert Core.enter(person, %{}) == {:error, :suspended}
    assert Core.fetch_session(token) == :error
  end

  test "nothing of the account can be changed here, nor can it sign in with a password" do
    {:ok, a, _, _} = Core.enter(person(), %{})
    refused = {:error, :directory_account}
    new = "another long secret 1"
    secret = Core.new_totp_secret()
    {challenge, _} = Core.passkey_registration(a)

    assert Core.issue_setup_link(a, @actor) == refused
    assert Core.complete_setup(a, %{password: new, password_confirmation: new}) == refused
    assert Core.account_from_setup_token(Core.setup_token(a)) == :error
    assert Core.enable_totp(a, secret, totp_code(secret)) == refused
    assert Core.enrol_passkey(a, challenge, %{}) == refused
    assert Core.add_passkey(a, proof(), challenge, %{}, nil) == refused
    assert Core.set_my_totp(a, proof(), secret, totp_code(secret), nil) == refused
    assert {:error, _} = Core.disable_my_totp(a, proof(), nil)
    assert {:error, _} = Core.new_recovery_codes(a, proof())
    assert Core.reset_totp(a, @actor) == refused
    assert Core.update_my_profile(a, %{"name" => "X"}, a) == refused
    assert Core.confirm_identity(a, proof()) == refused
    assert {:error, _} = Core.change_my_password(a, password(), %{password: new}, nil)
    assert Core.authenticate_platform_admin(a.email, "") == :error
    assert Core.authenticate_platform_admin(a.email, password()) == :error

    kept = Core.get_platform_admin(a.id)
    assert {kept.name, kept.hashed_password, kept.totp_secret} == {a.name, nil, nil}
    # Ending their sessions here is the cell's to do.
    assert {:ok, 1} = Core.revoke_sessions(a, @actor)
  end
end
