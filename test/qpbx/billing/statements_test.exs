defmodule QPBX.Billing.StatementsTest do
  @moduledoc "The monthly drafts: a customer each, sections, discounts, made again, left once approved."
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.{Billing, Core}
  alias QPBX.Billing.{Day, Statement, Statements}
  alias QPBX.Core.Scope

  @actor {:system, "test"}
  @month ~D[2027-04-01]

  setup do
    {:ok, _} = Core.update_platform_settings(%{billing_currency: "EUR"}, @actor)
    plan = plan_fixture()
    {:ok, _} = Billing.put_prices(plan, %{monthly: "30", extension_price: "3"}, @actor)
    {r, _} = reseller_admin_fixture(%{plan_ids: [plan.id]})
    %{plan: plan, reseller: r}
  end

  defp record(t, range, attrs \\ %{}) do
    rows =
      for n <- range do
        Map.merge(
          %{
            tenant_id: t.id,
            tenant_name: t.name,
            plan_id: t.plan_id,
            day: Date.new!(2027, 4, 1) |> Date.add(n - 1),
            extensions: 0,
            suspended: false,
            seconds: %{}
          },
          attrs
        )
      end

    Repo.insert_all(Day, rows)
  end

  defp money(d), do: Decimal.to_string(d)

  test "a direct company and a reseller with its companies; their discounts", c do
    [t, a, b] = for n <- ~w(Direct Beta Alpha), do: tenant_fixture(%{name: n, plan_id: c.plan.id})
    of_reseller = %{reseller_id: c.reseller.id, reseller_name: c.reseller.name}
    record(t, 1..30, %{extensions: 1})
    # The 1st of May is not April's.
    record(t, 31..31, %{extensions: 90})
    record(a, 1..30, of_reseller)
    record(b, 1..15, of_reseller)
    {:ok, _} = Billing.put_discount(c.reseller, "12.5", @actor)

    {:ok, _} = Billing.draft_statements(~D[2027-04-20])
    all = Billing.list_statements(@month)
    direct = Enum.find(all, &(&1.tenant_id == t.id))
    resold = Enum.find(all, &(&1.reseller_id == c.reseller.id))

    assert %{status: "draft", currency: "EUR", customer_name: "Direct", month: @month} = direct
    assert money(direct.total) == "33.00" and direct.discount_percent == nil

    assert [
             %{
               lines: [
                 %{kind: "plan", days: 30},
                 %{kind: "extensions", used: 1, price: %Decimal{}}
               ]
             }
           ] =
             direct.sections

    assert Enum.map(resold.sections, &{&1.name, money(&1.total)}) == [
             {"Alpha", "15.00"},
             {"Beta", "30.00"}
           ]

    assert resold.customer_name == c.reseller.name
    # 12.5% of 45 is 5.625.
    assert {"45.00", "5.63", "39.37"} =
             {money(resold.subtotal), money(resold.discount), money(resold.total)}

    assert Billing.list_statements(~D[2027-05-01]) == []

    # The reseller's scope sees its own, a company's none of a reseller's.
    seen = fn scope -> Scope.run(scope, fn -> Enum.map(Repo.all(Statement), & &1.id) end) end
    assert seen.(%Scope{kind: :reseller, reseller_id: c.reseller.id}) == [resold.id]
    assert seen.(%Scope{kind: :tenant, tenant_id: a.id}) == []
  end

  test "a company moved to a reseller, and one deleted since, are charged for their days", c do
    t = tenant_fixture(%{plan_id: c.plan.id})
    record(t, 1..10)
    record(t, 11..20, %{reseller_id: c.reseller.id, reseller_name: c.reseller.name})
    {:ok, _} = Core.delete_tenant(t, @actor)

    {:ok, made} = Billing.draft_statements(@month)
    mine = Enum.filter(made, &(&1.tenant_id == t.id or &1.reseller_id == c.reseller.id))
    assert Enum.map(mine, &money(&1.total)) == ["10.00", "10.00"]
  end

  test "made again: drafts follow the prices, approved ones stay, an empty one goes", c do
    [a, b] = for _ <- 1..2, do: tenant_fixture(%{plan_id: c.plan.id})
    for t <- [a, b], do: record(t, 1..30)
    {:ok, _} = Billing.draft_statements(@month)
    get = fn t -> Repo.get_by(Statement, tenant_id: t.id) end
    get.(a) |> Ecto.Changeset.change(status: "approved") |> Repo.update!()
    before = get.(b)

    {:ok, _} = Billing.put_prices(c.plan, %{monthly: "60"}, @actor)
    {:ok, _} = Billing.draft_statements(@month)
    assert money(get.(a).total) == "30.00"
    assert money(get.(b).total) == "60.00" and get.(b).id == before.id

    {:ok, _} = Billing.delete_prices(c.plan, @actor)
    {:ok, _} = Billing.draft_statements(@month)
    assert get.(a) && get.(b) == nil
  end

  test "last month's are made once, from the 2nd to the 8th", c do
    t = tenant_fixture(%{plan_id: c.plan.id})
    record(t, 1..30)
    assert {:ok, []} = Statements.draft_last_month(~U[2027-05-01 12:30:00Z])
    assert {:ok, []} = Statements.draft_last_month(~U[2027-05-09 12:30:00Z])
    assert {:ok, [_ | _]} = Statements.draft_last_month(~U[2027-05-03 12:30:00Z])
    assert {:ok, []} = Statements.draft_last_month(~U[2027-05-04 12:30:00Z])
    assert [%{month: @month}] = Repo.all(from s in Statement, where: s.tenant_id == ^t.id)

    {:ok, _} = Core.update_platform_settings(%{billing_currency: nil}, @actor)
    assert Billing.draft_statements(@month) == {:error, :no_currency}
  end
end
