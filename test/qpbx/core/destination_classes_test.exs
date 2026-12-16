defmodule QPBX.Core.DestinationClassesTest do
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.Core

  @actor {:system, "test"}
  @p %QPBX.Core.Scope{kind: :platform}

  defp by_key(key), do: Enum.find(Core.list_destination_classes(), &(&1.key == key))

  test "a class of the platform's own: prefixes, plans and minute limits use it" do
    {:ok, sat} =
      Core.create_destination_class(
        @p,
        %{key: "satellite", name: "Satellite", position: 5, risky: true},
        @actor
      )

    {:ok, nc} = Core.create_number_class(@p, %{prefix: "+8816", class: "satellite"}, @actor)
    plan = plan_fixture(allowed_destination_classes: ~w(local satellite))

    {:ok, plan} =
      Core.update_plan(plan, %{"class_minutes" => %{"minutes_satellite_per_day" => 5}}, @actor)

    t = tenant_fixture(plan_id: plan.id)

    {:ok, t} =
      Core.update_tenant(t, %{limit_overrides: %{"minutes_satellite_per_day" => 2}}, @actor)

    assert Core.effective_limits(t)["minutes_satellite_per_day"] == 2

    platform = Core.telephony_platform()
    rule = Core.number_rule(@p)
    assert QPBX.Core.Numbers.classify("+881612345678", rule, platform) == "satellite"
    assert "satellite" in platform.risky_classes
    assert List.last(platform.class_order) == "satellite"

    # In use by a prefix, then by a plan; once free it goes, with its limits.
    assert {:error, cs} = Core.delete_destination_class(@p, sat, @actor)
    assert errors_on(cs)[:key] == ["is in use"]
    {:ok, _} = Core.delete_number_class(@p, nc.id, @actor)
    assert {:error, _} = Core.delete_destination_class(@p, sat, @actor)
    {:ok, _} = Core.update_plan(plan, %{allowed_destination_classes: ["local"]}, @actor)
    assert {:ok, _} = Core.delete_destination_class(@p, sat, @actor)
    assert Core.get_plan!(plan.id).class_minutes == %{}
    assert Core.get_tenant!(t.id).limit_overrides == %{}
  end

  test "the class for numbers matching no prefix moves to the one chosen; there is always one" do
    assert Core.telephony_platform().home_class == "local"
    {:ok, _} = Core.update_destination_class(@p, by_key("mobile"), %{home: true}, @actor)
    assert Core.telephony_platform().home_class == "mobile"
    refute by_key("local").home

    assert {:error, cs} =
             Core.update_destination_class(@p, by_key("mobile"), %{home: false}, @actor)

    assert errors_on(cs)[:home]
    assert {:error, _} = Core.delete_destination_class(@p, by_key("international"), @actor)
  end

  test "the key is fixed; new plans allow what is marked so; unknown classes are refused" do
    assert {:error, cs} = Core.update_destination_class(@p, by_key("local"), %{key: "x"}, @actor)
    assert errors_on(cs)[:key]
    assert {:error, _} = Core.create_destination_class(@p, %{key: "a_b", name: "x"}, @actor)
    assert {:error, _} = Core.create_destination_class(@p, %{key: "local", name: "x"}, @actor)

    assert plan_fixture().allowed_destination_classes == ~w(local mobile international)

    {:ok, _} =
      Core.update_destination_class(@p, by_key("international"), %{in_new_plans: false}, @actor)

    assert plan_fixture().allowed_destination_classes == ~w(local mobile)

    assert {:error, cs} = Core.create_number_class(@p, %{prefix: "+1", class: "mars"}, @actor)
    assert errors_on(cs)[:class]
  end

  test "limits sent the old way, beside the others, are kept with the plan's other minutes" do
    plan = plan_fixture(minutes_premium_per_day: 3)
    {:ok, plan} = Core.update_plan(plan, %{"minutes_local_per_hour" => 9}, @actor)
    assert plan.class_minutes == %{"minutes_premium_per_day" => 3, "minutes_local_per_hour" => 9}
    {:ok, plan} = Core.update_plan(plan, %{"minutes_local_per_hour" => nil}, @actor)
    assert plan.class_minutes == %{"minutes_premium_per_day" => 3}

    for bad <- [%{"minutes_mars_per_day" => 1}, %{"minutes_local_per_day" => -1}],
        do: assert({:error, _} = Core.update_plan(plan, bad, @actor))
  end
end
