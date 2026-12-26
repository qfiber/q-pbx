defmodule QPBX.Directory.SettingsKeptTest do
  @moduledoc "What a cell's companies use stays when a directory's settings are copied over it."
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  import QPBX.SharedSettingsHelpers
  alias QPBX.{Billing, Core, DirectoryNginx, Notify, Repo}
  alias QPBX.Core.{NumberRule, Plan, Scope}

  @moduletag :capture_log
  @actor {:system, "t"}
  @platform %Scope{kind: :platform}

  setup do
    DirectoryNginx.setup_directory()
    DirectoryNginx.join()
  end

  test "a company on a plan of the cell's own goes on as before" do
    class("village")
    limits = %{"minutes_village_per_day" => 9}

    own =
      plan(%{
        name: "Basic",
        max_extensions: 3,
        allowed_destination_classes: ["local", "village"],
        class_minutes: limits
      })

    tenant = tenant_fixture(%{plan_id: own.id, limit_overrides: %{"max_queues" => 2}})
    sold = plan(%{name: "Sold"})
    {:ok, _} = Core.create_reseller(%{name: "R", slug: "rs", plan_ids: [sold.id]}, @actor)
    _unused = plan(%{name: "Unused"})
    class("unused")
    before = Core.effective_limits(Core.get_tenant!(tenant.id))

    seeds =
      Enum.reject(
        DirectoryNginx.content()["destination_classes"],
        &(&1["key"] in ~w(village unused))
      )

    row = plan_row("Basic", %{"max_extensions" => 1})

    assert %{settings_error: nil} =
             DirectoryNginx.copy(%{
               "destination_classes" => seeds,
               "plans" => [row, plan_row("Basic (this cell)")]
             })

    now = Core.get_tenant!(tenant.id)
    assert now.plan_id == own.id

    assert Core.effective_limits(now) ==
             Map.drop(before, for(p <- Plan.periods(), do: "minutes_unused_per_#{p}"))

    assert now.plan.allowed_destination_classes == ["local", "village"]

    assert Enum.map(Core.list_plans(), &{&1.name, &1.from_directory}) == [
             {"Basic", true},
             {"Basic (this cell)", true},
             {"Basic (this cell 2)", false},
             {"Sold", false}
           ]

    keys = for %{from_directory: false, key: k} <- Core.list_destination_classes(), do: k
    assert keys == ["village"]

    assert Enum.map(Core.offered_plans(Core.list_plans()), & &1.name) == [
             "Basic",
             "Basic (this cell)"
           ]

    assert Core.offered_plans([sold]) == [sold]

    # The company can still be changed, and one of the directory's that it drops stays for its companies.
    {:ok, _} = Core.update_tenant(now, %{name: "Renamed", plan_id: row["id"]}, @actor)
    DirectoryNginx.copy(%{"plans" => [plan_row("Other")]})
    assert %{plan: %{name: "Basic", from_directory: false}} = Core.get_tenant!(tenant.id)
    assert "Basic (this cell)" not in Enum.map(Core.list_plans(), & &1.name)
  end

  test "plans of the directory that swap their names" do
    [a, b] = [plan_row("A"), plan_row("B")]
    DirectoryNginx.copy(%{"plans" => [a, b]})

    assert %{settings_error: nil} =
             DirectoryNginx.copy(%{"plans" => [%{a | "name" => "B"}, %{b | "name" => "A"}]})

    assert Core.get_plan!(a["id"]).name == "B"
    assert Core.get_plan!(b["id"]).name == "A"
  end

  test "a new directory, as installed, empties nothing" do
    seeds = DirectoryNginx.content() |> Map.merge(%{"number_format" => nil, "plans" => []})
    currency("ILS")
    own = plan(%{name: "Own"})
    price(own)
    class("village")
    prefix("+97259", "village")

    {:ok, _} =
      Core.put_special_numbers(@platform, %{country_code: "49", numbers: ["11X"]}, @actor)

    {:ok, _} = Notify.save_email_template("test", "en", %{subject: "Mine", body: "B"}, @actor)
    tenant = tenant_fixture(%{plan_id: own.id})

    {:ok, rule} =
      Core.put_number_rule(%Scope{kind: :tenant, tenant_id: tenant.id}, %{area_code: "3"}, @actor)

    Repo.update_all(where(NumberRule, id: ^rule.id), set: [country_code: "49"])
    mine = DirectoryNginx.content()

    assert %{settings_error: nil} = DirectoryNginx.copy(seeds)
    now = DirectoryNginx.content()

    for kind <-
          ~w(plans prices number_classes special_numbers email_texts number_format platform_settings),
        do: assert({kind, now[kind]} == {kind, mine[kind]})

    assert "village" in Enum.map(now["destination_classes"], & &1["key"])
    assert Core.offered_plans(Core.list_plans()) == Core.list_plans()
  end

  test "a directory in another country: this cell's companies dial as before" do
    {:ok, _} =
      Core.put_number_rule(
        @platform,
        %{country_code: "972", area_code: "3", special_numbers: ["*XXXX"]},
        @actor
      )

    tenant = tenant_fixture()
    follower = tenant_fixture(%{plan_id: tenant.plan_id})
    scope = %Scope{kind: :tenant, tenant_id: tenant.id}

    dialling = fn ->
      Map.take(
        Core.number_rule(scope),
        ~w(country_code national_prefix international_prefixes area_code special_numbers ring_tone)a
      )
    end

    before = dialling.()

    uk = %{
      "country_code" => "44",
      "national_prefix" => "0",
      "international_prefixes" => ["00"],
      "special_numbers" => [],
      "area_code" => nil
    }

    assert %{settings_error: nil} = DirectoryNginx.copy(%{"number_format" => uk})
    assert Core.number_rule(@platform).country_code == "44"
    assert dialling.() == before
    assert Enum.all?(Core.emergency_callers(), &(&1.country_code == "972"))

    # From then on the directory's own changes reach the companies that follow it.
    new = %Scope{kind: :tenant, tenant_id: follower.id}
    Core.reset_tenant_number_rule(@platform, follower.id, @actor)
    DirectoryNginx.copy(%{"number_format" => %{uk | "area_code" => "20"}})
    assert Core.number_rule(new).area_code == "20"
    assert dialling.() == before
  end

  test "the same country without special numbers there: the cell's stay" do
    {:ok, _} =
      Core.put_number_rule(@platform, %{country_code: "49", special_numbers: ["11X"]}, @actor)

    tenant = tenant_fixture()
    format = put_in(DirectoryNginx.content(), ["number_format", "special_numbers"], [])

    for clock <- ["24", "12"] do
      assert %{settings_error: nil} =
               DirectoryNginx.copy(put_in(format, ["platform_settings", "clock"], clock))

      assert Core.number_rule(%Scope{kind: :tenant, tenant_id: tenant.id}).special_numbers == [
               "11X"
             ]
    end

    # Once the directory has the same, they are the directory's, and so is a later change.
    listed = &put_in(format, ["number_format", "special_numbers"], &1)

    assert DirectoryNginx.copy(listed.(["19X"])).settings_error =~
             "country 49: 11X only here, 19X only on"

    assert Core.number_rule(@platform).special_numbers == ["11X"]
    assert %{settings_error: nil} = DirectoryNginx.copy(listed.(["11X"]))
    assert %{settings_error: nil} = DirectoryNginx.copy(listed.(["19X"]))
    assert Core.number_rule(@platform).special_numbers == ["19X"]
  end

  test "a plan nobody is on any more stays while its last days are to be billed" do
    currency("ILS")
    own = plan(%{name: "Own"})
    price(own)
    tenant = tenant_fixture(%{plan_id: own.id})
    Billing.Day.record()
    {:ok, _} = Core.delete_tenant(tenant, @actor)
    DirectoryNginx.copy(%{"plans" => [plan_row("Sold")]})
    assert Enum.map(Core.list_plans(), & &1.name) == ["Own", "Sold"]
    assert [_] = Billing.list_prices()
  end
end
