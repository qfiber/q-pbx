defmodule QPBX.Core.PasskeysTest do
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Core.Sessions
  alias QPBX.FakeAuthenticator, as: Fake

  defp enrolled(account, fake \\ Fake.new()) do
    {challenge, options} = Core.passkey_registration(account)
    {:ok, account, codes} = Core.enrol_passkey(account, challenge, Fake.create(fake, options))
    {hd(Core.list_passkeys(account)), codes, fake}
  end

  defp sign_in(account, fake, count, opts \\ []) do
    {challenge, options} = Core.passkey_sign_in(account)
    Core.verify_passkey(account, challenge, Fake.get(fake, options, count, opts))
  end

  test "enrolled at sign-in: the first second factor, with recovery codes; sign-in with it" do
    admin = platform_admin_fixture()
    refute Core.two_factor?(admin)

    {passkey, codes, fake} = enrolled(admin)
    assert passkey.name == "Test key"
    assert length(codes) == 10
    assert Core.two_factor?(admin)
    assert Core.requires_totp?(admin)
    assert Core.recovery_codes_left(Repo.reload!(admin)) == 10

    # The sign-in's options name the key; it signs; the count moves on.
    {_, options} = Core.passkey_sign_in(admin)
    assert [%{id: _}] = options.allowCredentials
    assert {:ok, %{sign_count: 1, last_used_at: %DateTime{}}} = sign_in(admin, fake, 1)
    assert {:ok, _} = sign_in(admin, fake, 5)

    # An account that has a second factor cannot enrol another at sign-in.
    {challenge, options} = Core.passkey_registration(admin)

    assert {:error, :already_enabled} =
             Core.enrol_passkey(admin, challenge, Fake.create(Fake.new(), options))

    assert [%{action: "account.passkey_add"}] =
             Repo.all(from a in Core.AuditLog, where: a.action == "account.passkey_add")
  end

  test "refused: a wrong signature, another key, a count going back, an old challenge, another site" do
    user = user_fixture(tenant_fixture(), "tenant_user")
    {_, _, fake} = enrolled(user)
    assert {:ok, _} = sign_in(user, fake, 3)

    assert {:error, :invalid} = sign_in(user, fake, 4, key: Fake.new().key)
    assert {:error, :invalid} = sign_in(user, fake, 3)
    assert {:error, :invalid} = sign_in(user, fake, 2)
    assert {:error, :invalid} = sign_in(user, fake, 9, origin: "https://evil.example.com")
    assert {:error, :invalid} = sign_in(user, fake, 9, origin: "http://localhost.evil.com")

    # Signed for one challenge, sent with another.
    {_, options} = Core.passkey_sign_in(user)
    {other, _} = Core.passkey_sign_in(user)
    assert {:error, :invalid} = Core.verify_passkey(user, other, Fake.get(fake, options, 10))

    # Someone else's account does not take this key.
    other_user = user_fixture(tenant_fixture(), "tenant_user")
    {challenge, options} = Core.passkey_sign_in(other_user)

    assert {:error, :invalid} =
             Core.verify_passkey(other_user, challenge, Fake.get(fake, options, 11))

    assert {:ok, _} = sign_in(user, fake, 12)
  end

  test "a passkey that keeps no count (always 0) signs in each time" do
    user = user_fixture(tenant_fixture(), "tenant_user")
    {_, _, fake} = enrolled(user)
    assert {:ok, _} = sign_in(user, fake, 0)
    assert {:ok, _} = sign_in(user, fake, 0)
  end

  test "My account: added after the password, other sessions end; removed, never the last for an admin" do
    admin = user_fixture(tenant_fixture(), "tenant_admin")
    {admin, _secret} = totp_enabled(admin)
    {_, keep} = Sessions.create(admin)
    {_, _} = Sessions.create(admin)

    {challenge, options} = Core.passkey_registration(admin)
    params = Fake.create(Fake.new(), options)
    assert {:error, :password} = Core.add_passkey(admin, "wrong", challenge, params, keep.id)
    assert {:ok, _, nil} = Core.add_passkey(admin, password(), challenge, params, keep.id)
    [passkey] = Core.list_passkeys(admin)
    assert [%{id: id}] = Sessions.list(admin)
    assert id == keep.id

    # The same key again is refused (the browser is told to exclude it).
    {challenge, options} = Core.passkey_registration(admin)
    assert [_] = options.excludeCredentials

    # The app's codes off: allowed while the passkey stays, recovery codes kept.
    admin = Repo.reload!(admin) |> Repo.preload(:user_role)
    left = Core.recovery_codes_left(admin)
    assert {:ok, admin} = Core.disable_my_totp(admin, password(), keep.id)
    assert Core.recovery_codes_left(admin) == left

    # Now the passkey is the admin's only second factor: it stays.
    assert {:error, :password} = Core.remove_passkey(admin, passkey.id, "wrong", keep.id)
    assert {:error, :required} = Core.remove_passkey(admin, passkey.id, password(), keep.id)

    assert {:error, :not_found} =
             Core.remove_passkey(admin, Ecto.UUID.generate(), password(), keep.id)

    _ = challenge

    # A tenant user may remove the last one; the recovery codes go with it.
    user = user_fixture(tenant_fixture(), "tenant_user")
    {p, _, _} = enrolled(user)
    user = Repo.reload!(user)
    assert {:ok, user} = Core.remove_passkey(user, p.id, password(), nil)
    refute Core.two_factor?(user)
    assert Core.recovery_codes_left(user) == 0
  end

  test "a recovery code passes the second step of a passkey-only account; a reset removes the keys" do
    admin = platform_admin_fixture()
    {_, [code | _], _} = enrolled(admin)
    admin = Repo.reload!(admin)
    assert {:ok, admin} = Core.verify_totp(admin, code)
    assert {:error, _} = Core.verify_totp(admin, code)
    assert {:error, _} = Core.verify_totp(admin, "123456")

    assert {:ok, admin} = Core.reset_totp(admin, platform_admin_fixture())
    refute Core.passkeys?(admin)
    refute Core.two_factor?(admin)
  end

  test "the origin: the relying party or a name under it, over HTTPS" do
    alias QPBX.Core.Passkeys
    assert Passkeys.origin_ok?("https://q-pbx.org", "q-pbx.org")
    assert Passkeys.origin_ok?("https://acme.q-pbx.org", "q-pbx.org")
    refute Passkeys.origin_ok?("http://acme.q-pbx.org", "q-pbx.org")
    refute Passkeys.origin_ok?("https://evilq-pbx.org", "q-pbx.org")
    refute Passkeys.origin_ok?("https://q-pbx.org.evil.com", "q-pbx.org")
    assert Passkeys.origin_ok?("http://localhost:4000", "localhost")
    refute Passkeys.origin_ok?("http://localhost:4000", "q-pbx.org")
  end
end
