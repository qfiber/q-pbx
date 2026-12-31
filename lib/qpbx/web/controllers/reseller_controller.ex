defmodule QPBX.Web.ResellerController do
  @moduledoc "Reseller admin: opening and leaving a company's portal as its admin (R-3), and the month's usage as CSV (the platform's too)."
  use QPBX.Web, :controller
  alias QPBX.{Core, Telephony}
  alias QPBX.Web.{Auth, CSV}

  def open(conn, %{"id" => id}) do
    case Auth.open_tenant(conn, id) do
      {:ok, conn} -> redirect(conn, to: ~p"/app")
      :error -> redirect(conn, to: ~p"/reseller/tenants")
    end
  end

  def leave(conn, _params) do
    case get_session(conn, :acting_tenant) do
      nil -> redirect(conn, to: ~p"/reseller")
      id -> conn |> Auth.leave_tenant() |> redirect(to: ~p"/reseller/tenants/#{id}")
    end
  end

  @directions ~w(inbound outbound internal)
  @counted ~w(extensions numbers)a

  def usage(conn, params) do
    month = month(params["month"])
    counts = Core.count_by_tenant()

    rows =
      for %{tenant: t, usage: u} <- Telephony.usage_by_tenant(conn.assigns.current_scope, month) do
        [name(month), t.name, t.slug] ++
          Enum.flat_map(@directions, &[u[&1][:calls] || 0, u[&1][:seconds] || 0]) ++
          Enum.map(@counted, &(counts[t.id][&1] || 0))
      end

    head =
      ~w(month organization slug) ++
        Enum.flat_map(@directions, &["#{&1}_calls", "#{&1}_seconds"]) ++ @counted

    CSV.send_rows(conn, "usage-#{name(month)}.csv", [head | rows])
  end

  @doc "The month of `YYYY-MM` as its first day; `default` (this month) for anything else."
  def month(text, default \\ Date.utc_today()) do
    case Date.from_iso8601("#{text}-01") do
      {:ok, day} -> day
      _ -> Date.beginning_of_month(default)
    end
  end

  def name(day), do: day |> Date.to_iso8601() |> String.slice(0, 7)
end
