defmodule QPBX.Web.Api.Helpers do
  @moduledoc """
  Imported into every API controller: one-line operation descriptions (`op/5`) and replies.
  Security is not here: `QPBX.Web.Api.Auth` (key, rate limit) runs in the router and
  `QPBX.Web.Api.Authorize` (scope, key kind) in every API controller, both from these
  descriptions.
  """
  import Plug.Conn
  alias QPBX.Web.Api.{Fallback, Page, Schemas}

  @doc """
  An operation: tag, summary, scope (`read`, `write`, `calls`, `fax`, `admin`), audience
  (`:tenant`, `:platform`, `:any`); options `response` (a schema, `{:list, schema}`, or nil
  for 204), `body`, `params`, `status`, `description`, `reseller` (true: also a reseller's key by
  itself, without `X-Tenant`; the action then handles scope kind `:reseller`).
  """
  def op(tag, summary, scope, audience, opts \\ []),
    do: Map.merge(%{tag: tag, summary: summary, scope: scope, audience: audience}, Map.new(opts))

  @doc "Replies with `%{data: ...}`, the record rendered."
  def data(conn, value, status \\ 200),
    do: conn |> put_status(status) |> Phoenix.Controller.json(%{data: Schemas.render(value)})

  @doc "Replies with one page of a fully loaded list."
  def paged(conn, items, params, opts \\ []) do
    case Page.paginate(items, params, opts) do
      {:ok, page, next} ->
        Phoenix.Controller.json(conn, %{data: Schemas.render(page), next_cursor: next})

      {:error, message} ->
        Fallback.call(conn, {:error, {:bad_request, message}})
    end
  end

  @doc """
  Replies to a Core result: `{:ok, rec}` or a bare record with the record (`status`), `:ok`,
  `{:ok, _}` or `{:ok, _, _}` with 204 (no body), `nil` as not found, errors through `QPBX.Web.Api.Fallback`.
  """
  def reply(conn, result, status \\ 200)
  def reply(conn, :ok, _), do: send_resp(conn, 204, "")
  def reply(conn, {:ok, _}, 204), do: send_resp(conn, 204, "")
  def reply(conn, {:ok, _, _}, 204), do: send_resp(conn, 204, "")
  def reply(conn, {:ok, rec}, status), do: data(conn, rec, status)
  def reply(conn, {:ok, rec, _}, status), do: data(conn, rec, status)
  def reply(conn, nil, _), do: Fallback.call(conn, {:error, :not_found})
  # A getter's record as it is (not wrapped in :ok).
  def reply(conn, %{__struct__: s} = rec, status) when s != Ecto.Changeset,
    do: data(conn, rec, status)

  def reply(conn, error, _), do: Fallback.call(conn, error)

  @doc "Saves the request's body as `owner`'s logo (a reseller or company) and replies with `view` of it."
  def put_brand_logo(conn, owner, theme, view) when theme in ~w(light dark) do
    with {:ok, bin, conn} <- read_body(conn, length: 512 * 1024 + 1),
         {:ok, owner} <- QPBX.Notify.put_brand_logo(owner, theme, bin, actor(conn)) do
      data(conn, view.(owner))
    else
      {:more, _, conn} ->
        reply(conn, {:error, :too_large})

      {:error, r} when r in [:timeout, :closed] ->
        {:error, {:bad_request, "the picture could not be read"}}

      error ->
        error
    end
  end

  def put_brand_logo(conn, _owner, _theme, _view), do: reply(conn, nil)

  @doc "Spec parameter for a query filter."
  def query(name, description, schema \\ %{type: "string"}),
    do: %{name: name, in: "query", description: description, schema: schema}

  @doc "Spec parameters for a report's range of days (`QPBX.Telephony.ReportRange`)."
  def report_days do
    day = %{type: "string", format: "date"}

    [
      query("from", "first day (the tenant's time zone; default: 7 days up to the last)", day),
      query("to", "last day (default today; at most 366 days)", day)
    ]
  end

  @doc "Spec schema for a list of objects with these properties."
  def objects(properties),
    do: %{type: "array", items: %{type: "object", properties: properties}}

  @doc """
  A large collection paged in the database, newest first (`QPBX.Web.Api.Page.keyset/1`):
  `fetch.(limit_plus_one, before)` returns the rows; `at` is their time field.
  """
  def keyset_paged(conn, params, at, fetch) do
    with {:ok, limit, before} <- params |> Page.keyset() |> bad_request() do
      {page, next} = fetch.(limit + 1, before) |> Page.next(limit, at)
      Phoenix.Controller.json(conn, %{data: Schemas.render(page), next_cursor: next})
    end
  end

  @doc "A list returned whole: the usual list body with no next page."
  def whole_list(conn, items),
    do: Phoenix.Controller.json(conn, %{data: Schemas.render(items), next_cursor: nil})

  @doc "An import's report (`QPBX.Migration`), item by item."
  def import_report(conn, report) do
    items = Enum.map(report.items, &Map.take(&1, [:kind, :name, :status, :notes]))
    data(conn, %{items: items, stopped: report.stopped})
  end

  @doc "Spec schema of `stopped` in it."
  def import_stopped,
    do: %{
      type: "boolean",
      description:
        "true: the import ended at the last item, since the directory of this installation's cells did not reserve its name; the same import again adds the rest"
    }

  @doc "The request's scope (from its API key)."
  def scope(conn), do: conn.assigns.current_scope

  @doc "Who acts: the request's API key."
  def actor(conn), do: conn.assigns.api_key

  @doc "A text error from Core (a bad filter or cursor) as a 400; anything else passes through."
  def bad_request({:error, message}) when is_binary(message),
    do: {:error, {:bad_request, message}}

  def bad_request(other), do: other
end
