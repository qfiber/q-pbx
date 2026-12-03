defmodule QPBX.Telephony.Cdrs.Search do
  @moduledoc """
  Call records for tenant admins: the search, the CSV export stream and the daily totals.
  Used through `QPBX.Telephony.Cdrs` (and `QPBX.Telephony`).
  """
  import Ecto.Query
  alias QPBX.Core.Scope
  alias QPBX.Repo
  alias QPBX.Telephony.{Cdr, Cdrs}

  @doc """
  The tenant's legs, newest first. Filters (all optional): `from`, `to` (dates, the tenant's
  time zone), `number` (part of the caller or destination), `direction`, `disposition`, `leg`
  ("a" by default: one row per call; "all"). Options: `limit`, `offset`, `before:
  {started_at, id}` (the rows after that one, for keyset paging).
  """
  def search(%Scope{kind: :tenant, tenant_id: tid} = scope, filters, timezone, opts \\ []) do
    Scope.run(scope, fn -> Repo.all(query(tid, filters, timezone, opts)) end)
  end

  @doc "Runs `fun` with a stream of every matching leg (for CSV export), oldest first."
  def stream(%Scope{kind: :tenant, tenant_id: tid} = scope, filters, timezone, fun) do
    Scope.run(scope, fn ->
      q =
        query(tid, filters, timezone, [])
        |> exclude(:order_by)
        |> exclude(:limit)
        |> order_by(asc: :started_at)

      fun.(Repo.stream(q, max_rows: 500))
    end)
  end

  @doc "Daily totals: `[%{day, direction, calls, answered, seconds}]`, newest first."
  def usage_daily(%Scope{kind: :tenant, tenant_id: tid} = scope, days \\ 31) do
    since = Date.add(Date.utc_today(), -days)

    Scope.run(scope, fn ->
      Repo.all(
        from u in "usage_daily",
          where: u.tenant_id == type(^tid, :binary_id) and u.day >= ^since,
          order_by: [desc: u.day, asc: u.direction],
          select: %{
            day: u.day,
            direction: u.direction,
            calls: u.calls,
            answered: u.answered,
            seconds: u.seconds
          }
      )
    end)
  end

  defp query(tid, f, tz, opts) do
    filtered = filters(from(c in Cdr, as: :cdr, where: c.tenant_id == ^tid), f, tz)

    base =
      case f["extension"] do
        n when is_binary(n) and n != "" ->
          # One extension's calls: it called (its a-leg) or was rung (a leg to it), one row a
          # call (the a-leg when there is one).
          mine =
            where(filtered, [c], (c.leg == "a" and c.caller_number == ^n) or c.destination == ^n)

          from(
            c in subquery(
              from(c in mine, distinct: c.call_uuid, order_by: [c.call_uuid, asc: c.leg])
            )
          )

        _ ->
          if f["leg"] == "all", do: filtered, else: where(filtered, [c], c.leg == "a")
      end

    q =
      from c in base,
        order_by: [desc: c.started_at, desc: c.id],
        limit: ^Keyword.get(opts, :limit, 50),
        offset: ^Keyword.get(opts, :offset, 0)

    # Keyset paging (the API): rows after the last one of the previous page.
    case opts[:before] do
      {at, id} ->
        where(q, [c], fragment("(?, ?) < (?, ?)", c.started_at, c.id, ^at, type(^id, :binary_id)))

      nil ->
        q
    end
  end

  defp filters(q, f, tz) do
    q = if d = date(f["from"]), do: where(q, [c], c.started_at >= ^day_start(d, tz)), else: q

    q =
      if d = date(f["to"]),
        do: where(q, [c], c.started_at < ^day_start(Date.add(d, 1), tz)),
        else: q

    q =
      if f["direction"] in Cdrs.directions(),
        do: where(q, [c], c.direction == ^f["direction"]),
        else: q

    q =
      if f["disposition"] in ~w(answered busy no_answer failed),
        do: where(q, [c], c.disposition == ^f["disposition"]),
        else: q

    q = if f["problems"] in ["1", "true", true], do: problems(q), else: q

    case digits(f["number"]) do
      "" ->
        q

      n ->
        like = "%" <> n <> "%"
        where(q, [c], like(c.caller_number, ^like) or like(c.destination, ^like))
    end
  end

  # Calls with a problem (troubleshooting): a leg that failed, ended by a media timeout or an
  # answer never confirmed, or was answered but received no audio at all.
  @problem_causes ~w(MEDIA_TIMEOUT RECOVERY_ON_TIMER_EXPIRE INCOMPATIBLE_DESTINATION
                     NETWORK_OUT_OF_ORDER DESTINATION_OUT_OF_ORDER)

  defp problems(q) do
    where(
      q,
      [c],
      exists(
        from o in Cdr,
          where:
            o.tenant_id == parent_as(:cdr).tenant_id and o.call_uuid == parent_as(:cdr).call_uuid and
              (o.disposition == "failed" or o.hangup_cause in ^@problem_causes or
                 (o.billsec > 2 and
                    fragment("(?->>'rtp_audio_in_media_packet_count') = '0'", o.facts)))
      )
    )
  end

  # Only digits, + and *: never LIKE wildcards from the user.
  defp digits(nil), do: ""
  defp digits(s), do: String.replace(s, ~r/[^0-9+*]/, "")

  defp date(s) when is_binary(s) and s != "" do
    case Date.from_iso8601(s) do
      {:ok, d} -> d
      _ -> nil
    end
  end

  defp date(_), do: nil

  defp day_start(date, tz) do
    case DateTime.new(date, ~T[00:00:00], tz || "Etc/UTC") do
      {:ok, dt} -> DateTime.shift_zone!(dt, "Etc/UTC")
      {:gap, _, dt} -> DateTime.shift_zone!(dt, "Etc/UTC")
      {:ambiguous, dt, _} -> DateTime.shift_zone!(dt, "Etc/UTC")
      _ -> DateTime.new!(date, ~T[00:00:00], "Etc/UTC")
    end
  end
end
