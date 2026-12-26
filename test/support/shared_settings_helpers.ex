defmodule QPBX.SharedSettingsHelpers do
  @moduledoc "What a platform decides once (`QPBX.Directory.Settings`), for the tests of its copying."
  use Boundary, top_level?: true, check: [in: false, out: false]
  import Ecto.Query
  alias QPBX.{Billing, Core, Repo}
  alias QPBX.Core.Scope

  @actor {:system, "t"}
  @platform %Scope{kind: :platform}

  def plan(attrs) do
    {:ok, plan} = Core.create_plan(attrs, @actor)
    plan
  end

  def price(plan, attrs \\ %{}) do
    all = %{monthly: "10", included_extensions: 0, extension_price: "1", included_minutes: 0}
    {:ok, price} = Billing.put_prices(plan, Map.merge(all, attrs), @actor)
    price
  end

  def currency(code),
    do: {:ok, _} = Core.update_platform_settings(%{billing_currency: code}, @actor)

  def prefix(prefix, class),
    do: {:ok, _} = Core.create_number_class(@platform, %{prefix: prefix, class: class}, @actor)

  def class(key, attrs \\ %{}) do
    attrs = Map.merge(%{key: key, name: key}, attrs)
    {:ok, _} = Core.create_destination_class(@platform, attrs, @actor)
  end

  @doc "A plan and a prefix as the directory sends them."
  def plan_row(name, more \\ %{}),
    do: Map.merge(%{"id" => Ecto.UUID.generate(), "name" => name}, more)

  def prefix_row(prefix, class), do: %{"prefix" => prefix, "class" => class, "note" => nil}

  @doc "The audit entries of the copies taken."
  def applied do
    Repo.all(
      from a in Core.AuditLog,
        where: a.action == "directory.settings_applied",
        order_by: a.inserted_at,
        select: a.changes
    )
  end
end
