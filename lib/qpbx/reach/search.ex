defmodule QPBX.Reach.Search do
  @moduledoc "A company's Reach calls for its admins and its software: the list and the summary."
  import Ecto.Query
  alias QPBX.Core.{LocalDay, Scope}
  alias QPBX.Reach.Call
  alias QPBX.Repo

  @doc """
  The company's calls, newest first. Filters (all optional): `from`, `to` (the days they were
  asked for, in time zone `tz`), `number` (part of it), `ivr_id`, `status`, `outcome` (of calls
  that are done), `external_id`. Options: `limit`, `offset`, `before: {inserted_at, id}` (the
  rows after that one, for keyset paging).
  """
  def list(%Scope{kind: :tenant, tenant_id: tid} = scope, filters, tz, opts \\ []) do
    q =
      from c in Call,
        where: c.tenant_id == ^tid,
        order_by: [desc: c.inserted_at, desc: c.id],
        limit: ^Keyword.get(opts, :limit, 50),
        offset: ^Keyword.get(opts, :offset, 0)

    q =
      filters
      |> Enum.filter(fn {_, v} -> is_binary(v) and v != "" end)
      |> Enum.reduce(q, &filter(&1, &2, tz))

    Scope.run(scope, fn -> q |> before(opts[:before]) |> Repo.all() end)
  end

  defp before(q, nil), do: q

  defp before(q, {at, id}),
    do:
      where(q, [c], fragment("(?, ?) < (?, ?)", c.inserted_at, c.id, ^at, type(^id, :binary_id)))

  defp filter({"from", day}, q, tz) do
    if at = LocalDay.first(day, tz), do: where(q, [c], c.inserted_at >= ^at), else: q
  end

  defp filter({"to", day}, q, tz) do
    if at = LocalDay.after_last(day, tz), do: where(q, [c], c.inserted_at < ^at), else: q
  end

  # Only digits: never LIKE wildcards, and a number typed as dialled matches without its zero.
  defp filter({"number", typed}, q, _tz) do
    digits = typed |> String.replace(~r/\D/, "") |> String.replace(~r/\A0+/, "")
    where(q, [c], like(c.number, ^"%#{digits}%"))
  end

  defp filter({"ivr_id", id}, q, _tz) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> where(q, [c], c.ivr_id == ^id)
      :error -> where(q, false)
    end
  end

  defp filter({"status", s}, q, _tz), do: where(q, [c], c.status == ^s)

  defp filter({"outcome", o}, q, _tz),
    do: where(q, [c], c.status == "done" and c.outcome == ^o)

  defp filter({"external_id", id}, q, _tz), do: where(q, [c], c.external_id == ^id)
  defp filter(_, q, _tz), do: q

  @doc """
  `%{waiting, in_progress, today, answered_today}`: calls waiting to be placed, ringing or
  answered now, and of those asked for today (in `tz`) all and the answered.
  """
  def summary(%Scope{kind: :tenant, tenant_id: tid} = scope, tz) do
    today = tz |> DateTime.now!() |> DateTime.to_date() |> LocalDay.start(tz)

    Scope.run(scope, fn ->
      Repo.one(
        from c in Call,
          where: c.tenant_id == ^tid and (c.status != "done" or c.inserted_at >= ^today),
          select: %{
            waiting: filter(count(), c.status == "waiting"),
            in_progress: filter(count(), c.status in ["ringing", "answered"]),
            today: filter(count(), c.inserted_at >= ^today),
            answered_today: filter(count(), c.inserted_at >= ^today and not is_nil(c.answered_at))
          }
      )
    end)
  end
end
