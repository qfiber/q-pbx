defmodule QPBX.Core.ReservationsTest do
  @moduledoc """
  Which names Core reserves and releases, at each place that writes one. The directory is a stand-in here;
  `QPBX.Directory.ReservationsTest` has the real one.
  """
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Core.{ApiKey, Did, Reservations, Scope, SsoSettings, Tenant, User}

  @actor {:system, "test"}

  defmodule Fake do
    @moduledoc false
    @behaviour QPBX.Core.Reservations
    def member?, do: config().member
    def directory?, do: false
    def beside_cells(_names, write), do: write.()
    def managed?, do: false
    def tells_alerts?, do: false
    def settings_changing, do: :ok

    def reserve(entries, ticket, organization) do
      send(config().pid, {:acting, organization})
      # Never a transaction, so never a lock, held open while the directory is asked.
      send(config().pid, {:reserved, entries, ticket, QPBX.Repo.in_transaction?()})

      with :ok <- config().answer,
           do: {:ok, Enum.map(entries, &{&1.kind, &1.value}) -- Map.get(config(), :held, [])}
    end

    def release(entries, ticket) do
      send(config().pid, {:released, entries, ticket})
      :ok
    end

    defp config, do: Application.fetch_env!(:qpbx, __MODULE__)
  end

  setup do
    old = Application.fetch_env!(:qpbx, Reservations)
    on_exit(fn -> Application.put_env(:qpbx, Reservations, old) end)
    Application.put_env(:qpbx, Reservations, Fake)
    directory(false)
    tenant = tenant_fixture()
    scope = %Scope{kind: :tenant, tenant_id: tenant.id}
    directory(true)
    {:ok, tenant: tenant, scope: scope, platform: %Scope{kind: :platform}}
  end

  defp directory(member, answer \\ :ok),
    do: Application.put_env(:qpbx, Fake, %{member: member, answer: answer, pid: self()})

  defp names(entries), do: entries |> Enum.map(&{&1.kind, &1.value}) |> Enum.sort()

  defp reserved do
    assert_receive {:reserved, entries, ticket, in_transaction}
    refute in_transaction
    refute_received {:reserved, _, _, _}
    {names(entries), Enum.uniq(Enum.map(entries, & &1.organization)), ticket}
  end

  defp released do
    assert_receive {:released, entries, ticket}, 2_000
    {names(entries), ticket}
  end

  defp trunk(platform) do
    {:ok, t} =
      Core.create_trunk(
        platform,
        %{name: "c", auth_mode: "ip", addresses: [%{host: "198.51.100.7"}]},
        @actor
      )

    t
  end

  defp extension(scope) do
    {:ok, ext} = Core.create_extension(scope, %{number: "101", name: "A"}, @actor)
    ext
  end

  test "an organization with its admin, in one batch; deleted, all of its names but its numbers",
       %{platform: platform} do
    attrs = %{
      "name" => "New",
      "slug" => "new",
      "custom_domain" => "Pbx.New.example",
      "timezone" => "Etc/UTC",
      "locale" => "en",
      "plan_id" => plan_fixture().id
    }

    admin = %{"email" => "Boss@new.example", "name" => "Boss"}
    assert {:ok, %{tenant: t}} = Core.create_tenant_with_admin(attrs, admin, @actor)

    all = [
      {"domain", "new.#{Core.sip_base_domain()}"},
      {"domain", "pbx.new.example"},
      {"slug", "new"},
      {"user_email", "boss@new.example"}
    ]

    assert {^all, [id], _} = reserved()
    assert id == t.id

    # Nothing reserved is no question to the directory: an extension, a softphone, a new name.
    scope = %Scope{kind: :tenant, tenant_id: t.id}
    ext = extension(scope)
    {:ok, _, _} = Core.add_device(scope, ext, %{label: "", kind: "softphone"}, @actor)
    {:ok, _} = Core.update_tenant(t, %{name: "Newer"}, @actor)
    refute_received {:reserved, _, _, _}

    trunk = trunk(platform)
    attrs = %{number: "+442079460123", trunk_id: trunk.id, tenant_id: t.id}
    {:ok, _} = Core.create_did(platform, attrs, @actor)
    assert {[{"number", "+442079460123"}], [^id], _} = reserved()

    {:ok, _} = Core.delete_tenant(t, @actor)
    assert {^all, _} = released()
  end

  test "a reseller, its brand's domain and its admins", _ do
    {:ok, r} = Core.create_reseller(%{name: "R", slug: "sells"}, @actor)
    assert {[{"slug", "sells"}], [id], _} = reserved()
    assert id == r.id

    {:ok, r} = Core.update_reseller_brand(r, %{portal_domain: "a.example"}, @actor)
    assert {[{"domain", "a.example"}], [^id], _} = reserved()
    {:ok, r} = Core.update_reseller_brand(r, %{portal_domain: "b.example"}, @actor)
    assert {[{"domain", "b.example"}], [^id], ticket} = reserved()
    assert {[{"domain", "a.example"}], ^ticket} = released()

    {:ok, one} = Core.create_reseller_admin(r, %{email: "one@r.example", name: "1"}, @actor)
    assert {[{"reseller_admin_email", "one@r.example"}], [^id], _} = reserved()
    {:ok, _} = Core.create_reseller_admin(r, %{email: "two@r.example", name: "2"}, @actor)
    reserved()
    {:ok, _} = Core.delete_reseller_admin(one, @actor)
    assert {[{"reseller_admin_email", "one@r.example"}], _} = released()

    {:ok, _} = Core.delete_reseller(r, @actor)

    assert {[
              {"domain", "b.example"},
              {"reseller_admin_email", "two@r.example"},
              {"slug", "sells"}
            ], _} = released()
  end

  test "an own domain, a number, a user", %{tenant: t, scope: scope, platform: platform} do
    {:ok, t} = Core.update_tenant_domain(t, %{custom_domain: "own.example"}, @actor)
    assert {[{"domain", "own.example"}], [id], _} = reserved()
    assert id == t.id
    {:ok, _} = Core.update_tenant_domain(t, %{custom_domain: ""}, @actor)
    assert {[{"domain", "own.example"}], _} = released()

    trunk = trunk(platform)
    attrs = %{number: "+442079460001", trunk_id: trunk.id}
    {:ok, main} = Core.create_did(platform, attrs, @actor)
    assert {_, [nil], _} = reserved()
    backup = %{number: "+442079460002", trunk_id: trunk.id, alias_of_id: main.id}
    {:ok, _} = Core.create_did(platform, backup, @actor)
    reserved()
    # Given to an organization, a number stays as it is.
    {:ok, main} = Core.update_did(platform, main, %{tenant_id: t.id}, @actor)
    refute_received {:reserved, _, _, _}
    {:ok, main} = Core.update_did(platform, main, %{number: "+442079460003"}, @actor)
    assert {[{"number", "+442079460003"}], [^id], _} = reserved()
    assert {[{"number", "+442079460001"}], _} = released()
    {:ok, _} = Core.delete_did(platform, main, @actor)
    assert {[{"number", "+442079460002"}, {"number", "+442079460003"}], _} = released()

    {:ok, u} = Core.invite_user(scope, %{email: "u@example.com", name: "U"}, @actor)
    assert {[{"user_email", "u@example.com"}], [^id], _} = reserved()
    {:ok, _} = Core.delete_user(scope, u.id, @actor)
    assert {[{"user_email", "u@example.com"}], _} = released()
  end

  test "a phone's MAC goes with the last device that has it", %{scope: scope} do
    ext = extension(scope)
    ata = &%{label: "p#{&1}", kind: "ata", mac: "00:0B:82:00:00:01", port: &1}
    {:ok, one, _} = Core.add_device(scope, ext, ata.(1), @actor)
    assert {[{"mac", "000b82000001"}], _, _} = reserved()
    {:ok, _, _} = Core.add_device(scope, ext, ata.(2), @actor)
    reserved()

    {:ok, _} = Core.delete_device(scope, one.id, @actor)
    refute_receive {:released, _, _}, 200
    {:ok, _} = Core.delete_extension(scope, ext, @actor)
    assert {[{"mac", "000b82000001"}], _} = released()
  end

  test "API keys and SCIM tokens, only as their hash", %{tenant: t, scope: scope} do
    hash = &Base.encode16(:crypto.hash(:sha256, &1), case: :lower)
    {:ok, key, token} = Core.create_api_key(scope, %{name: "k", scopes: ["read"]}, @actor)
    api_key = hash.(token)
    assert {[{"api_key", ^api_key}], _, _} = reserved()
    {:ok, _} = Core.revoke_api_key(scope, key.id, @actor)
    assert {[{"api_key", ^api_key}], _} = released()
    assert {:error, :not_found} = Core.revoke_api_key(scope, key.id, @actor)

    directory(false)
    admin = user_fixture(t)
    directory(true)
    assert {:error, :no_sso} = Core.new_scim_token(scope, admin)

    Repo.insert!(%SsoSettings{
      tenant_id: t.id,
      issuer: "https://i.example",
      client_id: "c",
      client_secret: "s",
      provider: %{},
      email_domains: ["example.com"]
    })

    {:ok, first} = Core.new_scim_token(scope, admin)
    first = hash.(first)
    assert {[{"scim_token", ^first}], _, _} = reserved()
    {:ok, second} = Core.new_scim_token(scope, admin)
    second = hash.(second)
    assert {[{"scim_token", ^second}], _, _} = reserved()
    assert {[{"scim_token", ^first}], _} = released()
    {:ok, _} = Core.delete_sso(scope, admin)
    assert {[{"scim_token", ^second}], _} = released()
  end

  test "SCIM: a new person, a changed address, both refused by the directory", %{tenant: t} do
    s = %SsoSettings{tenant_id: t.id, email_domains: ["example.com"]}
    attrs = %{user_name: "ann", email: "ann@example.com"}
    {:ok, ann} = Core.create_scim_user(s, attrs)
    assert {[{"user_email", "ann@example.com"}], [id], _} = reserved()
    assert id == t.id
    {:ok, ann} = Core.update_scim_user(s, ann, %{email: "anna@example.com"})
    assert {[{"user_email", "anna@example.com"}], _, _} = reserved()
    assert {[{"user_email", "ann@example.com"}], _} = released()

    for {answer, error} <- [
          {{:taken, [{"user_email", "bob@example.com"}]}, :taken},
          {:unavailable, :directory_unavailable}
        ] do
      directory(true, answer)
      bob = %{user_name: "bob", email: "bob@example.com"}
      assert {:error, ^error} = Core.create_scim_user(s, bob)
      assert {:error, ^error} = Core.update_scim_user(s, ann, %{email: "bob@example.com"})
    end

    refute Repo.get_by(User, email: "bob@example.com")
  end

  test "single sign-on makes no account the directory could not reserve", %{tenant: t} do
    s = %SsoSettings{
      tenant_id: t.id,
      issuer: "https://i.example",
      email_domains: ["example.com"],
      create_users: true
    }

    claims = %{"sub" => "1", "email" => "new@example.com", "name" => "New"}

    directory(true, :unavailable)
    assert {:error, :directory_unavailable} = Core.sso_sign_in(s, claims)
    directory(true, {:taken, [{"user_email", "new@example.com"}]})
    assert {:error, :other_account} = Core.sso_sign_in(s, claims)
    directory(true)
    assert {:ok, %User{}} = Core.sso_sign_in(s, claims)
    # Known now: signing in asks nobody.
    directory(true, :unavailable)
    assert {:ok, %User{}} = Core.sso_sign_in(s, claims)
  end

  test "a refusal reads as a name taken here, and nothing is written", ctx do
    %{tenant: t, scope: scope, platform: platform} = ctx
    trunk = trunk(platform)
    ext = extension(scope)

    refused = fn kind, value, message ->
      directory(true, {:taken, [{kind, value}]})
      assert message == "has already been taken" or message == "is in use"
    end

    refused.("number", "+442079460123", "has already been taken")
    did = %{number: "+442079460123", trunk_id: trunk.id}
    assert {:error, cs} = Core.create_did(platform, did, @actor)
    assert errors_on(cs) == %{number: ["has already been taken"]}
    assert cs.action == :insert

    refused.("mac", "001122334455", "has already been taken")
    phone = %{label: "", kind: "desk_phone", mac: "001122334455"}
    assert {:error, cs} = Core.add_device(scope, ext, phone, @actor)
    assert errors_on(cs) == %{mac: ["has already been taken"]}

    refused.("domain", "own.example", "is in use")
    domain = %{custom_domain: "own.example"}
    assert {:error, cs} = Core.update_tenant_domain(t, domain, @actor)
    assert errors_on(cs) == %{custom_domain: ["is in use"]}

    org = %{name: "N", slug: "n", timezone: "Etc/UTC", locale: "en", plan_id: t.plan_id}
    admin = %{email: "a@n.example", name: "A"}
    refused.("domain", "n.#{Core.sip_base_domain()}", "has already been taken")
    assert {:error, :tenant, cs} = Core.create_tenant_with_admin(org, admin, @actor)
    assert errors_on(cs) == %{slug: ["has already been taken"]}
    refused.("user_email", "a@n.example", "has already been taken")
    assert {:error, :admin, cs} = Core.create_tenant_with_admin(org, admin, @actor)
    assert errors_on(cs) == %{email: ["has already been taken"]}

    directory(true, :unavailable)
    assert {:error, :tenant, cs} = Core.create_tenant_with_admin(org, admin, @actor)
    assert Reservations.refusal(cs) == :unavailable

    assert errors_on(cs).slug == [
             "cannot be saved now: the central directory does not answer. Try again in a few minutes"
           ]

    assert {:error, %Ecto.Changeset{}} =
             Core.create_api_key(scope, %{name: "k", scopes: ["read"]}, @actor)

    refute Repo.exists?(Did)
    refute Repo.exists?(ApiKey)
    refute Repo.get_by(Tenant, slug: "n")
    refute Repo.get_by(User, email: "a@n.example")

    # What needs no name goes on, deletions too.
    assert {:ok, _} = Core.update_tenant(t, %{name: "Other"}, @actor)
    assert {:ok, _} = Core.delete_tenant(t, @actor)
    released()
  end

  test "a value wrong here is refused here, without asking", %{scope: scope} do
    assert {:error, cs} = Core.invite_user(scope, %{email: "no", name: "U"}, @actor)
    assert errors_on(cs).email == ["must be a valid email"]
    refute_received {:reserved, _, _, _}
  end

  test "what the write would refuse is refused before the directory is asked", ctx do
    %{tenant: t, scope: scope, platform: platform} = ctx
    directory(false)
    ext = extension(scope)
    trunk = trunk(platform)
    user = user_fixture(t)
    {:ok, _} = Core.create_did(platform, %{number: "+442079460123", trunk_id: trunk.id}, @actor)
    {:ok, _} = Core.create_reseller(%{name: "R", slug: "one"}, @actor)
    phone = &%{label: &1, kind: "desk_phone", mac: &2}
    {:ok, _, _} = Core.add_device(scope, ext, phone.("", "001122334455"), @actor)
    s = %SsoSettings{tenant_id: t.id, email_domains: ["example.com"]}
    {:ok, _} = Core.create_scim_user(s, %{user_name: "ann", email: "ann@example.com"})
    directory(true)

    none = Ecto.UUID.generate()
    wrong = fn {:error, cs} -> Map.keys(errors_on(cs)) end
    assert wrong.(Core.add_device(scope, ext, phone.("", "001122334466"), @actor)) == [:label]
    assert wrong.(Core.add_device(scope, ext, phone.("two", "001122334455"), @actor)) == [:mac]
    did = &%{number: &1, trunk_id: &2}
    assert wrong.(Core.create_did(platform, did.("+442079460123", trunk.id), @actor)) == [:number]
    assert wrong.(Core.create_did(platform, did.("+442079460124", none), @actor)) == [:trunk_id]
    assert wrong.(Core.create_reseller(%{name: "R", slug: "two"}, @actor)) == [:name]
    again = %{email: user.email, name: "U"}
    assert wrong.(Core.invite_user(scope, again, @actor)) == [:email]

    org = %{name: "N", slug: "n", timezone: "Etc/UTC", locale: "en", plan_id: none}
    assert wrong.(Core.create_tenant(org, @actor)) == [:plan_id]
    ann = %{user_name: "ann", email: "other@example.com"}
    assert {:error, :taken} = Core.create_scim_user(s, ann)
    refute_received {:reserved, _, _, _}
  end

  test "a write that fails gives up the names it newly reserved, and only those", %{tenant: t} do
    write = fn email, fun ->
      %User{tenant_id: t.id}
      |> User.changeset(%{email: email, name: "U"})
      |> Reservations.write(@actor, fun)
    end

    for error <- [{:error, :no}, {:error, :step, :no}] do
      assert write.("a@example.com", fn -> error end) == error
      {names, _, ticket} = reserved()
      after_it = ticket + 1
      assert {^names, ^after_it} = released()
    end

    # Reserved before, by another change or one whose fate is unknown.
    Application.put_env(:qpbx, Fake, %{
      member: true,
      answer: :ok,
      pid: self(),
      held: [{"user_email", "a@example.com"}]
    })

    write.("a@example.com", fn -> {:error, :no} end)
    refute_receive {:released, _, _}, 200

    # Raised, or written all the same: not for this to say.
    directory(true)
    assert_raise RuntimeError, fn -> write.("b@example.com", fn -> raise "x" end) end

    write.("c@example.com", fn ->
      Repo.insert!(%User{tenant_id: t.id, email: "c@example.com", name: "U", locale: "en"})
      {:error, :no}
    end)

    refute_receive {:released, _, _}, 200
  end

  test "whose doing a reservation is", %{tenant: t, scope: scope} do
    directory(false)
    user = user_fixture(t)
    {reseller, admin} = reseller_admin_fixture()
    directory(true)

    for {actor, id} <- [
          {user, t.id},
          {%ApiKey{tenant_id: t.id}, t.id},
          {admin, reseller.id},
          {%ApiKey{tenant_id: t.id, reseller_id: reseller.id}, reseller.id},
          {{:system, "sso"}, t.id},
          {{:system, "scim"}, t.id},
          {%Core.PlatformAdmin{id: Ecto.UUID.generate()}, nil},
          {%ApiKey{}, nil},
          {{:system, "cli"}, nil}
        ] do
      %User{tenant_id: scope.tenant_id}
      |> User.changeset(%{email: "a@example.com", name: "U"})
      |> Reservations.write(actor, fn -> :ok end)

      assert_received {:acting, ^id}
    end
  end

  test "every name in use, with its organization", %{tenant: t, scope: scope} do
    directory(false)
    user = user_fixture(t)
    {_, token} = api_key_fixture(scope)
    hash = Base.encode16(:crypto.hash(:sha256, token), case: :lower)

    assert names(Reservations.all()) ==
             Enum.sort([
               {"api_key", hash},
               {"domain", t.sip_domain},
               {"slug", t.slug},
               {"user_email", user.email}
             ])

    assert Enum.all?(Reservations.all(), &(&1.organization == t.id))
  end

  test "in no directory nothing is asked, and no query added", %{tenant: t, scope: scope} do
    Application.put_env(:qpbx, Reservations, QPBX.Directory.Reservations)
    on_exit(fn -> :persistent_term.erase({QPBX.Directory.Reservations, :member}) end)
    refute QPBX.Directory.Reservations.member?()
    me = self()
    event = [:qpbx, :repo, :query]

    :telemetry.attach(
      "reservations",
      event,
      fn _, _, m, _ -> send(me, {:query, m.query}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach("reservations") end)

    {:ok, user} = Core.invite_user(scope, %{email: "u@example.com", name: "U"}, @actor)
    {:ok, _} = Core.delete_user(scope, user.id, @actor)
    {:ok, _} = Core.delete_tenant(t, @actor)

    queries = Stream.repeatedly(fn -> receive(do: ({:query, q} -> q), after: (0 -> nil)) end)
    queries = Enum.take_while(queries, & &1)
    assert length(queries) > 5
    refute Enum.any?(queries, &(&1 =~ "directory_"))
  end
end
