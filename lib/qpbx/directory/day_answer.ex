defmodule QPBX.Directory.DayAnswer do
  @moduledoc """
  A cell's answer to `days` (`QPBX.Billing.days_for_directory/2`), read as untrusted: whole, or not at all. Whose the
  companies are is looked at by `QPBX.Directory.BillingDays`.
  """
  alias QPBX.Directory.Cells

  @most_rows 10_000
  # A company has fewer extensions than this, and talks less than in 10,000 calls all day.
  @most_extensions 100_000
  @most_seconds 86_400 * 10_000
  @most_classes 100
  @class ~r/\A[[:graph:]]{1,64}\z/

  @doc "`from` and `to` in `params`: the days asked for."
  @spec read(map(), map()) :: {:ok, map()} | :error
  def read(
        %{"since" => since, "through" => through, "days" => days} = answer,
        %{from: from, to: to}
      ) do
    before = from |> Date.from_iso8601!() |> Date.add(-1)
    to = Date.from_iso8601!(to)

    with {:ok, since} <- month(since),
         {:ok, through} <- date(through, before, Enum.max([before, to], Date)),
         {:ok, days} <- all(days, &day(&1, Date.add(before, 1), through)),
         {:ok, own} <- all(answer["own"], &Ecto.UUID.cast/1),
         {:ok, approved} <- all(answer["approved"], &approved/1),
         {:ok, discounts} <- all(answer["discounts"], &discount/1) do
      {:ok,
       %{
         since: since,
         through: through,
         days: Enum.uniq_by(days, &{&1.tenant_id, &1.day}),
         own: own,
         approved: approved,
         discounts: Enum.uniq_by(discounts, & &1.tenant_id)
       }}
    end
  end

  def read(_, _), do: :error

  defp all(rows, read) when is_list(rows) and length(rows) <= @most_rows do
    rows = Enum.map(rows, read)
    if :error in rows, do: :error, else: {:ok, Enum.map(rows, &elem(&1, 1))}
  end

  defp all(_, _), do: :error

  defp day(
         %{
           "tenant_id" => id,
           "day" => day,
           "tenant_name" => name,
           "reseller_id" => reseller,
           "plan_id" => plan,
           "extensions" => extensions,
           "suspended" => suspended,
           "seconds" => %{} = seconds
         },
         from,
         through
       )
       when is_binary(name) and extensions in 0..@most_extensions and is_boolean(suspended) and
              map_size(seconds) <= @most_classes do
    with {:ok, id} <- Ecto.UUID.cast(id),
         {:ok, plan} <- Ecto.UUID.cast(plan),
         {:ok, reseller} <- if(reseller, do: Ecto.UUID.cast(reseller), else: {:ok, nil}),
         {:ok, day} <- date(day, from, through),
         true <-
           Enum.all?(seconds, fn {k, s} -> k =~ @class and s in 0..@most_seconds end) do
      {:ok,
       %{
         tenant_id: id,
         day: day,
         tenant_name: Cells.line(name),
         reseller_id: reseller,
         plan_id: plan,
         extensions: extensions,
         suspended: suspended,
         seconds: seconds
       }}
    else
      _ -> :error
    end
  end

  defp day(_, _, _), do: :error

  defp approved(%{"month" => month, "tenant_id" => id}) do
    with {:ok, month} <- month(month),
         {:ok, id} <- Ecto.UUID.cast(id),
         do: {:ok, %{month: month, tenant_id: id}}
  end

  defp approved(_), do: :error

  defp discount(%{"tenant_id" => id, "percent" => percent}) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         {:ok, percent} <- percent(percent),
         do: {:ok, %{tenant_id: id, percent: percent}}
  end

  defp discount(_), do: :error

  defp month(text) do
    case date(text, ~D[2000-01-01], Date.utc_today()) do
      {:ok, %{day: 1}} = month -> month
      _ -> :error
    end
  end

  defp date(text, first, last) do
    with true <- is_binary(text),
         {:ok, date} <- Date.from_iso8601(text),
         true <- Date.compare(date, first) != :lt and Date.compare(date, last) != :gt,
         do: {:ok, date},
         else: (_ -> :error)
  end

  # By its text first: a number such as 1e999999999 takes all memory when compared.
  defp percent(text) do
    with true <- is_binary(text) and text =~ ~r/\A\d{1,3}(\.\d{1,2})?\z/,
         percent = Decimal.new(text),
         false <- Decimal.gt?(percent, 100),
         do: {:ok, percent},
         else: (_ -> :error)
  end
end
