defmodule QPBX.BillingTest do
  @moduledoc "Plan prices, discounts, and the hourly record of the companies' days."
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.{Billing, Core}
  alias QPBX.Billing.{Day, Recorder}
  alias QPBX.Core.AuditLog
  alias QPBX.Telephony.Cdr

  @actor {:system, "test"}

  defp currency,
    do: {:ok, _} = Core.update_platform_settings(%{billing_currency: " eur "}, @actor)

  defp talked(t, class, seconds, at) do
    id = Ecto.UUID.generate()

    Repo.insert!(%Cdr{
      tenant_id: t.id,
      leg_uuid: id,
      call_uuid: id,
      leg: "b",
      direction: "outbound",
      destination_class: class,
      started_at: at,
      ended_at: DateTime.add(at, seconds),
      duration: seconds,
      billsec: seconds,
      disposition: "answered"
    })
  end

  defp day(t, date), do: Repo.get_by(Day, tenant_id: t.id, day: date)

  test "prices: a currency first, checked, audited as text, removed" do
    plan = plan_fixture()
    assert {:error, cs} = Billing.put_prices(plan, %{monthly: "10"}, @actor)
    assert errors_on(cs).monthly == ["choose the currency first"]

    assert {:error, cs} = Core.update_platform_settings(%{billing_currency: "euro"}, @actor)
    assert [_] = errors_on(cs).billing_currency
    currency()
    assert Core.platform_settings().billing_currency == "EUR"

    for bad <- [
          %{monthly: nil},
          %{monthly: "-1"},
          %{monthly: "1.00001"},
          %{monthly: "1e30"},
          %{monthly: "NaN"},
          %{monthly: "1", included_minutes: -1},
          %{monthly: "1", included_classes: ["nosuch"]},
          %{monthly: "1", minute_prices: %{"nosuch" => "1"}},
          %{monthly: "1", minute_prices: %{"local" => "x"}},
          %{monthly: "1", minute_prices: %{"local" => %{}}}
        ],
        do: assert({:error, %Ecto.Changeset{}} = Billing.put_prices(plan, bad, @actor))

    assert Billing.list_prices() == []

    {:ok, p} =
      Billing.put_prices(
        plan,
        %{
          monthly: "49.90",
          included_extensions: 5,
          extension_price: 3,
          included_minutes: 500,
          included_classes: ["", "local"],
          minute_prices: %{"local" => " 0.0125 ", "mobile" => 0.1, "premium" => ""}
        },
        @actor
      )

    assert p.included_classes == ["local"]
    assert p.minute_prices == %{"local" => "0.0125", "mobile" => "0.1"}
    assert %{changes: %{"monthly" => "49.90"}} = Repo.get_by!(AuditLog, action: "billing.prices")

    {:ok, _} = Billing.put_prices(plan, %{monthly: "60"}, @actor)
    assert [%{included_minutes: 500} = p] = Billing.list_prices()
    assert Decimal.equal?(p.monthly, 60)

    {:ok, _} = Billing.delete_prices(plan, @actor)
    assert Billing.delete_prices(plan, @actor) == nil
    assert Billing.list_prices() == []
  end

  test "discounts: a reseller or a company without one; none takes it away" do
    plan = plan_fixture()
    {r, _} = reseller_admin_fixture(%{plan_ids: [plan.id]})
    t = tenant_fixture(%{plan_id: plan.id})

    for bad <- ["0", "101", "x", "1.234"],
        do: assert({:error, %Ecto.Changeset{}} = Billing.put_discount(t, bad, @actor))

    {:ok, _} = Billing.put_discount(t, "10", @actor)
    {:ok, _} = Billing.put_discount(t, "12.5", @actor)
    {:ok, _} = Billing.put_discount(r, "20", @actor)
    assert [%{tenant_id: tid, percent: p}, %{tenant_id: nil}] = Billing.list_discounts()
    assert tid == t.id and Decimal.equal?(p, "12.5")

    {:ok, _} = Billing.put_discount(t, "", @actor)
    assert {:ok, nil} = Billing.put_discount(t, nil, @actor)
    assert [%{reseller_id: rid}] = Billing.list_discounts()
    assert rid == r.id

    {:ok, t} = Core.update_tenant(t, %{reseller_id: r.id}, @actor)
    assert Billing.put_discount(t, "5", @actor) == {:error, :has_reseller}
  end

  test "a company's day: its time zone, its last state, late talk time, kept after it is deleted" do
    # Midnight in Jerusalem (UTC+3) is 21:00 UTC.
    t = tenant_fixture(%{timezone: "Asia/Jerusalem"})

    {:ok, _} =
      Core.create_extension(Core.scope_for(user_fixture(t)), %{number: "101", name: "A"}, @actor)

    talked(t, "local", 100, ~U[2027-05-10 20:30:00Z])
    talked(t, "local", 7, ~U[2027-05-10 21:30:00Z])
    # Incoming, inside and emergency calls have no class.
    talked(t, nil, 500, ~U[2027-05-10 20:31:00Z])

    :ok = Day.record(~U[2027-05-10 20:40:00Z])

    assert %{extensions: 1, suspended: false, seconds: %{"local" => 100}} =
             d = day(t, ~D[2027-05-10])

    assert d.plan_id == t.plan_id and d.tenant_name == t.name
    # Not a day before the first record.
    assert day(t, ~D[2027-05-09]) == nil

    # Past midnight: a call that started before it is added to its day, whose state stays.
    talked(t, "mobile", 60, ~U[2027-05-10 20:59:00Z])
    {:ok, t} = Core.suspend(t, @actor)
    :ok = Day.record(~U[2027-05-10 21:40:00Z])

    assert %{suspended: false, seconds: %{"local" => 100, "mobile" => 60}} =
             day(t, ~D[2027-05-10])

    assert %{suspended: true, seconds: %{"local" => 7}} = day(t, ~D[2027-05-11])

    {:ok, _} = Core.delete_tenant(t, @actor)
    :ok = Day.record(~U[2027-05-10 22:40:00Z])
    assert %{suspended: true, seconds: %{"local" => 7}} = day(t, ~D[2027-05-11])
  end

  test "a company that moved to another cell is not counted here from then on, its last calls are" do
    t = tenant_fixture(%{timezone: "Etc/UTC"})
    :ok = Day.record(~U[2027-05-10 22:07:00Z])
    talked(t, "local", 90, ~U[2027-05-10 23:30:00Z])
    :ok = Core.hold_tenant(t.id)
    :ok = Core.tenant_gone(t.id, "b", "https://b.test")
    :ok = Day.record(~U[2027-05-11 00:07:00Z])

    assert %{suspended: false, seconds: %{"local" => 90}} = day(t, ~D[2027-05-10])
    assert day(t, ~D[2027-05-11]) == nil
  end

  test "a suspended reseller's company is recorded as suspended, with its reseller" do
    plan = plan_fixture()
    {r, _} = reseller_admin_fixture(%{plan_ids: [plan.id]})

    {:ok, t} =
      Core.update_tenant(tenant_fixture(%{plan_id: plan.id}), %{reseller_id: r.id}, @actor)

    {:ok, _} = Core.suspend(r, @actor)
    :ok = Recorder.perform(%Oban.Job{})

    assert [%{suspended: true, reseller_name: name}] =
             Repo.all(from d in Day, where: d.tenant_id == ^t.id)

    assert name == r.name
  end
end
