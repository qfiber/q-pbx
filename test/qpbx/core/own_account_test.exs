defmodule QPBX.Core.OwnAccountTest do
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Core.Sessions

  defp with_sessions(account) do
    {_, keep} = Sessions.create(account)
    {_, _other} = Sessions.create(account)
    keep
  end

  test "password: the current one first; the other sessions end, this one stays" do
    user = user_fixture(tenant_fixture(), "tenant_user")
    keep = with_sessions(user)

    new = %{
      "password" => "a much longer secret",
      "password_confirmation" => "a much longer secret"
    }

    assert {:error, cs} = Core.change_my_password(user, "wrong", new, keep.id)
    assert errors_on(cs)[:current_password]

    assert {:error, cs} =
             Core.change_my_password(
               user,
               password(),
               %{new | "password_confirmation" => "x"},
               keep.id
             )

    assert errors_on(cs)[:password_confirmation]

    assert {:ok, user} = Core.change_my_password(user, password(), new, keep.id)
    assert [%{id: id}] = Sessions.list(user)
    assert id == keep.id
    assert {:ok, _} = Core.authenticate_user(user.email, "a much longer secret")
  end

  test "2FA on with recovery codes; a code signs in once; a new phone; never off as the last factor" do
    user = user_fixture(tenant_fixture(), "tenant_user")
    keep = with_sessions(user)
    secret = Core.new_totp_secret()

    assert {:error, :password} =
             Core.set_my_totp(user, proof("", "wrong"), secret, totp_code(secret), keep.id)

    assert {:error, :code} = Core.set_my_totp(user, proof(), secret, "000000", keep.id)

    assert {:ok, user, codes} =
             Core.set_my_totp(user, proof(), secret, totp_code(secret), keep.id)

    assert length(codes) == 10 and Core.recovery_codes_left(user) == 10
    assert [_] = Sessions.list(user)

    # A recovery code works in place of the 6-digit code, once (spaces and capitals ignored).
    [first | _] = codes
    assert {:ok, user} = Core.verify_totp(user, " " <> String.upcase(first))
    assert Core.recovery_codes_left(user) == 9
    assert {:error, :invalid_code} = Core.verify_totp(user, first)

    # A new phone, only with a current code too: the old app's codes stop working.
    newer = Core.new_totp_secret()

    assert {:error, :current_code} =
             Core.set_my_totp(user, proof("000000"), newer, totp_code(newer), keep.id)

    assert {:ok, user, codes2} =
             Core.set_my_totp(user, proof(Enum.at(codes, 1)), newer, totp_code(newer), keep.id)

    assert {:error, _} = Core.verify_totp(%{user | totp_last_used_at: nil}, totp_code(secret, 2))

    assert {:error, :current_code} = Core.new_recovery_codes(user, proof())
    assert {:ok, user, fresh} = Core.new_recovery_codes(user, proof(hd(codes2)))
    refute Enum.any?(fresh, &(&1 in codes))

    assert {:error, :required} = Core.disable_my_totp(user, proof(hd(fresh)), keep.id)
    assert Core.totp_enabled?(QPBX.Repo.reload!(user))
  end

  test "profile: name and language only" do
    user = user_fixture(tenant_fixture(), "tenant_user")

    assert {:ok, %{name: "Noa", locale: "ar", email: email}} =
             Core.update_my_profile(
               user,
               %{"name" => "Noa", "locale" => "ar", "email" => "x@y.z"},
               user
             )

    assert email == user.email
    assert {:error, _} = Core.update_my_profile(user, %{"locale" => "xx"}, user)
  end

  test "an admin resets someone's 2FA within their tenant only; their sessions end" do
    t = tenant_fixture()
    admin_scope = Core.scope_for(user_fixture(t, "tenant_admin"))
    user = user_fixture(t, "tenant_user")
    secret = Core.new_totp_secret()
    {:ok, user} = Core.enable_totp(user, secret, totp_code(secret))
    with_sessions(user)

    other_scope = Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))
    assert {:error, :not_found} = Core.reset_user_totp(other_scope, user.id, :x)

    assert {:ok, user} = Core.reset_user_totp(admin_scope, user.id, admin_scope.account)
    refute Core.totp_enabled?(user)
    assert Sessions.list(user) == []
  end
end
