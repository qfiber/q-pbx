defmodule QPBX.Web.CellAnswersController do
  @moduledoc """
  What a cell answers its directory (`QPBX.Directory.ask_cells/2`), for its pages over all cells (#9, G-6):
  `POST /cell/<question>`, only reads (but for `own_before` of `days`). The directory shows a certificate of its own, which nginx gives in
  `X-Cell-Certificate` (always overwriting the client's) and the app checks; for anyone else, and in no
  directory, these routes do not exist. `reseller` in the body: only that reseller's companies.
  """
  use QPBX.Web, :controller
  alias QPBX.{Billing, Core, Directory, Telephony}
  alias QPBX.Core.Scope
  alias QPBX.Web.{CellHistory, Health, RealIP}

  plug :directory_only
  plug :one_reseller

  @call ~w(call_id tenant_id from to direction answered started_at emergency recording)a

  @doc "Its companies, each with its plan's name, reseller, suspension and how much of the limits it uses; not the copy of one that moved away."
  def companies(conn, params) do
    counts = Core.count_by_tenant()
    none = %{extensions: 0, numbers: 0}

    companies =
      for t <- companies(params), is_nil(t.moved_to) do
        t
        |> Map.take(~w(id name sip_domain reseller_id inserted_at)a)
        |> Map.merge(Map.get(counts, t.id, none))
        |> Map.merge(%{plan: t.plan && t.plan.name, suspended: Core.suspended?(t)})
      end

    json(conn, %{companies: companies})
  end

  @doc "Its calls in progress, each with its company's name."
  def calls(conn, params) do
    live = Telephony.list_live_calls(%Scope{kind: :platform})

    names =
      live |> Enum.map(& &1.tenant_id) |> Enum.uniq() |> Core.tenant_names(params["reseller"])

    calls =
      for c <- live,
          name = names[c.tenant_id],
          do:
            c
            |> Map.take(@call)
            |> Map.merge(%{company: name, from: Directory.line(c.from), to: Directory.line(c.to)})

    json(conn, %{calls: calls})
  end

  @doc "Its health as `/health` tells it, what is not in order, its release and its calls now."
  def health(conn, _params) do
    %{status: status, components: components} = Health.current()

    json(conn, %{
      status: status,
      failing: for({name, %{status: s}} <- components, s not in [:ok, :not_configured], do: name),
      release: :qpbx |> Application.spec(:vsn) |> to_string(),
      calls: Telephony.active_calls()
    })
  end

  @doc "Its alerts, a page of them, the open ones first."
  def alerts(conn, params), do: history(conn, "alerts", params)

  @doc "Its audit log, a page of it."
  def audit(conn, params), do: history(conn, "audit", params)

  defp history(conn, question, params) do
    case CellHistory.answer(question, params) do
      {:ok, answer} -> json(conn, answer)
      :error -> invalid(conn)
    end
  end

  @doc """
  Its companies' days `from`..`to` for the directory's statements (`QPBX.Billing.days_for_directory/2`). `own_before`:
  months before this one the directory does not bill.
  """
  def days(conn, params) do
    with {:ok, from} <- date(params["from"]),
         {:ok, to} <- date(params["to"]),
         :ok <- own_before(params) do
      json(conn, Billing.days_for_directory(from, to))
    else
      _ -> invalid(conn)
    end
  end

  defp own_before(%{"own_before" => month}),
    do: with({:ok, month} <- date(month), do: Billing.billed_here_before(month))

  defp own_before(_), do: :ok

  defp date(text) when is_binary(text), do: Date.from_iso8601(text)
  defp date(_), do: :error

  defp companies(%{"reseller" => id}),
    do: Enum.filter(Core.list_tenants(), &(&1.reseller_id == id))

  defp companies(_), do: Core.list_tenants()

  # Never everyone's for one that cannot be read.
  defp one_reseller(%{params: %{"reseller" => id}} = conn, _) do
    if is_binary(id) and match?({:ok, _}, Ecto.UUID.cast(id)),
      do: conn,
      else: invalid(conn)
  end

  defp one_reseller(conn, _), do: conn

  defp invalid(conn),
    do: conn |> put_status(422) |> json(%{error: "invalid_request"}) |> halt()

  defp directory_only(conn, _) do
    with true <- RealIP.loopback?(get_peer_data(conn).address),
         [certificate] <- get_req_header(conn, "x-cell-certificate"),
         true <- Directory.asked_by_directory?(certificate) do
      conn
    else
      _ -> conn |> put_status(404) |> json(%{error: "not_found"}) |> halt()
    end
  end
end
