defmodule QPBX.Core.PasskeysTest do
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Core.Sessions
  alias QPBX.FakeAuthenticator, as: Fake
  alias QPBX.Web.Origin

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

    # Each written down: likely a copy of the key in someone else's hands.
    back = Repo.all(from a in Core.AuditLog, where: a.action == "account.passkey_count_back")
    assert back |> Enum.map(& &1.changes["given"]) |> Enum.sort() == [2, 3]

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

  test "a passkey that keeps no count (always 0) signs in each time, never twice on one challenge" do
    user = user_fixture(tenant_fixture(), "tenant_user")
    {_, _, fake} = enrolled(user)
    assert {:ok, _} = sign_in(user, fake, 0)
    assert {:ok, _} = sign_in(user, fake, 0)

    # The same challenge and answer again (a copied cookie): spent.
    {challenge, options} = Core.passkey_sign_in(user)
    answer = Fake.get(fake, options, 0)
    assert {:ok, _} = Core.verify_passkey(user, challenge, answer)
    assert {:error, :invalid} = Core.verify_passkey(user, challenge, answer)
  end

  test "My account: added after the password, other sessions end; removed, never the last factor" do
    admin = user_fixture(tenant_fixture(), "tenant_admin")
    {admin, secret} = totp_enabled(admin)
    {:ok, admin, [c1, c2 | _]} = Core.new_recovery_codes(admin, proof(totp_code(secret)))
    {_, keep} = Sessions.create(admin)
    {_, _} = Sessions.create(admin)

    {challenge, options} = Core.passkey_registration(admin)
    params = Fake.create(Fake.new(), options)

    assert {:error, :password} =
             Core.add_passkey(admin, proof(c1, "wrong"), challenge, params, keep.id)

    assert {:error, :current_code} = Core.add_passkey(admin, proof(), challenge, params, keep.id)
    assert {:ok, admin, nil} = Core.add_passkey(admin, proof(c1), challenge, params, keep.id)
    [passkey] = Core.list_passkeys(admin)
    assert [%{id: id}] = Sessions.list(admin)
    assert id == keep.id

    # The same key again is refused (the browser is told to exclude it).
    {challenge, options} = Core.passkey_registration(admin)
    assert [_] = options.excludeCredentials

    # The app's codes off: allowed while the passkey stays, recovery codes kept.
    admin = Repo.reload!(admin) |> Repo.preload(:user_role)
    left = Core.recovery_codes_left(admin)
    assert {:ok, admin} = Core.disable_my_totp(admin, proof(c2), keep.id)
    assert Core.recovery_codes_left(admin) == left - 1

    # Now the passkey is the admin's only second factor: it stays.
    assert {:error, :required} = Core.remove_passkey(admin, passkey.id, proof(), keep.id)

    assert {:error, :not_found} =
             Core.remove_passkey(admin, Ecto.UUID.generate(), proof(), keep.id)

    _ = challenge

    # A tenant user's last one stays too.
    user = user_fixture(tenant_fixture(), "tenant_user")
    {p, _, _} = enrolled(user)
    user = Repo.reload!(user)
    assert {:error, :required} = Core.remove_passkey(user, p.id, proof(), nil)
    assert Core.two_factor?(user)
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

  test "the origin: the portal's address or a company's, over HTTPS" do
    alias QPBX.Core.Passkeys
    portal = URI.parse(Application.fetch_env!(:qpbx, :portal_url)).host
    company = tenant_fixture().sip_domain
    [_ | base] = String.split(company, ".", parts: 2)
    assert Passkeys.origin_ok?("https://#{portal}", "q-pbx.org")
    assert Passkeys.origin_ok?("https://#{company}", "q-pbx.org")
    refute Passkeys.origin_ok?("http://#{company}", "q-pbx.org")
    refute Passkeys.origin_ok?("https://#{company}:8443", "q-pbx.org")
    refute Passkeys.origin_ok?("https://elsewhere.#{base}", "q-pbx.org")
    refute Passkeys.origin_ok?("https://evilq-pbx.org", "q-pbx.org")
    refute Passkeys.origin_ok?("https://q-pbx.org.evil.com", "q-pbx.org")
    assert Passkeys.origin_ok?("http://localhost:4000", "localhost")
    refute Passkeys.origin_ok?("http://localhost:4000", "q-pbx.org")
  end

  test "of a company that came from another cell: for that cell's domain, on the company's address" do
    tenant = tenant_fixture()
    user = user_fixture(tenant)
    base = Core.sip_base_domain()
    assert Core.passkeys_here?(user, "portal.example.test")
    {_, %{rp: %{id: ours}}} = Core.passkey_registration(user)

    moved = "#{tenant.slug}.cell-a.example.test"
    tenant |> Ecto.Changeset.change(sip_domain: moved) |> Repo.update!()
    user = Core.get_user(user.id)
    {challenge, options} = Core.passkey_registration(user)
    assert options.rp.id == "cell-a.example.test"
    fake = Fake.new()
    at = "https://" <> moved
    {:ok, user, _} = Core.enrol_passkey(user, challenge, Fake.create(fake, options, at))
    assert {:ok, _} = sign_in(user, fake, 1, origin: at)
    assert Core.passkeys_here?(user, moved)
    refute Core.passkeys_here?(user, "portal.example.test")
    refute Core.passkeys_here?(user, "#{tenant.slug}.#{base}")

    # Nobody else's changed.
    assert {_, %{rp: %{id: ^ours}}} = Core.passkey_registration(platform_admin_fixture())
    uri = &URI.parse("https://" <> &1)
    assert Origin.allowed?(uri.(moved))
    refute Origin.allowed?(uri.("other.cell-a.example.test"))
  end
end
