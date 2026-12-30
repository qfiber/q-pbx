defmodule QPBX.FirstCell do
  @moduledoc """
  The new directory an installation hands itself up to (`QPBX.Directory.HandUp`), for tests where both are this one
  installation: what the directory does runs in a transaction without any of the installation's rows, which is rolled
  back, and what it had made by then answers the cell from there on.
  """
  use Boundary, top_level?: true, check: [in: false, out: false]
  @behaviour Plug
  import Ecto.Query
  import ExUnit.Callbacks
  alias QPBX.{Billing, Core, Directory, DirectoryNginx, Notify, Repo}
  alias QPBX.Directory.{Cell, HandUp, Settings}

  @actor {:system, "t"}
  @seeds ~w(local mobile international premium)
  @bookkeeping ~w(__meta__ from_directory directory_mark directory_mark_taken moved handed_up updated_at calls_share calls_grant
                  calls_proof tenants reseller plan number_rule password)a

  @doc "Invites this installation, still empty, to itself: its token. From here on it is no directory: make what it has."
  def invited do
    DirectoryNginx.setup_directory()
    {:ok, _, token} = Directory.invite_cell(cell(), @actor, :first_cell)
    DirectoryNginx.start()
    DirectoryNginx.cell()
    token
  end

  def cell, do: %{name: "here", address: "https://here.example.test"}

  @doc "Starts the directory: its address. `lose`: a function of a path and its body, false, or what of it gets lost: `:request`, `:answer`."
  def start(lose \\ fn _, _ -> false end) do
    made = start_supervised!({Agent, fn -> nil end})
    url = DirectoryNginx.start({__MODULE__, {made, lose}})
    DirectoryNginx.cell()
    {url, made}
  end

  @impl true
  def init(opts), do: opts

  @impl true
  def call(%{request_path: "/directory/join"} = conn, _) do
    enabled(true)
    {:ok, body, conn} = Plug.Conn.read_body(conn)
    %{"token" => token, "request" => request} = Jason.decode!(body)
    result = Directory.accept_cell(token, Base.decode64!(request))
    enabled(false)

    case result do
      {:ok, c, a} -> reply(conn, %{certificate: Base.encode64(c), authority: Base.encode64(a)})
      _ -> Plug.Conn.send_resp(conn, 401, "{}")
    end
  end

  def call(conn, {made, lose}) do
    {:ok, body, conn} = Plug.Conn.read_body(conn)
    body = Jason.decode!(body)

    case lose.(conn.request_path, body) do
      false ->
        reply(conn, answer(conn.request_path, body, made))

      :request ->
        Plug.Conn.send_resp(conn, 502, "")

      :answer ->
        answer(conn.request_path, body, made)
        Plug.Conn.send_resp(conn, 502, "")
    end
  end

  defp reply(conn, answer) do
    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(200, Jason.encode!(answer))
  end

  defp answer("/directory/hand_up", body, made),
    do: if(Agent.get(made, & &1), do: %{state: "done"}, else: take(body, made))

  defp answer("/directory/heartbeat", _, made) do
    there = Agent.get(made, & &1)
    %{time: "now", settings: there && hash(there.json)}
  end

  defp answer("/directory/settings", %{"part" => 0}, made) do
    json = Agent.get(made, & &1.json)
    %{version: hash(json), parts: 1, part: Base.encode64(json)}
  end

  defp answer("/directory/reseller", %{"id" => id, "part" => part}, made),
    do: Agent.get(made, & &1.parts[{id, part}])

  defp answer("/directory/shares", _, _), do: %{shares: []}
  defp answer("/directory/index/" <> _, _, _), do: %{taken: [], new: []}

  defp take(body, made) do
    cell = Repo.one!(Cell)
    {answer, there} = on_directory(fn -> with_made(Directory.take_hand_up(cell, body)) end)
    if there, do: Agent.update(made, fn _ -> there end)
    answer
  end

  defp with_made({:ok, %{state: "done"} = answer}), do: {answer, made()}
  defp with_made({:ok, answer}), do: {answer, nil}

  # What the directory has now, for the cell's later questions and the test.
  defp made do
    cell = Repo.one!(Cell)

    parts =
      for {r, _} <- Core.list_resellers(), part <- ~w(password logo_light logo_dark), into: %{} do
        {:ok, answer} = Directory.reseller_part(cell, r.id, part)
        {{r.id, part}, answer}
      end

    %{
      json: Settings.json(),
      parts: parts,
      rows: rows(),
      cells:
        Repo.all(from c in Directory.ResellerCell, select: {c.reseller_id, c.cell_id, c.tenants}),
      audit: Enum.map(Core.list_audit_logs(), & &1.action),
      state: cell.hand_up
    }
  end

  @doc "Runs `fun` on a new directory, which has nothing of this installation, and undoes it."
  def on_directory(fun) do
    {:error, result} =
      Repo.transaction(fn ->
        enabled(true)
        empty()
        Repo.rollback({:done, fun.()})
      end)

    {:done, result} = result
    result
  after
    enabled(false)
  end

  defp enabled(value) do
    config = Application.get_env(:qpbx, Directory)
    Application.put_env(:qpbx, Directory, Keyword.put(config, :enabled, value))
  end

  defp empty do
    for schema <- [
          Billing.Day,
          Billing.Handover,
          Billing.Statement,
          Core.Tenant,
          Core.ResellerAdmin,
          Core.Reseller,
          Billing.Price,
          Billing.Discount,
          Core.Plan,
          Core.NumberClass,
          Core.CountrySpecialNumbers,
          Core.NumberRule,
          Notify.Alerts.Preference,
          "email_templates"
        ],
        do: Repo.delete_all(schema)

    Repo.delete_all(Core.DestinationClass)

    # As a new installation has them, under ids of its own.
    for {key, n} <- Enum.with_index(@seeds, 1) do
      Repo.insert!(%Core.DestinationClass{
        key: key,
        name: String.capitalize(key),
        position: n,
        home: key == "local",
        abroad: key == "international",
        in_new_plans: key != "premium",
        risky: key in ~w(international premium)
      })
    end

    Repo.update_all(Core.PlatformSettings, set: [billing_currency: nil, date_format: "dmy"])
  end

  @doc "Every row that decides something for a company or a reseller, but for what says whose it is and when it changed."
  def rows do
    for schema <- [
          Core.Plan,
          Billing.Price,
          Billing.Discount,
          Core.NumberRule,
          Core.CountrySpecialNumbers,
          Core.DestinationClass,
          Core.NumberClass,
          Core.PlatformLimits,
          Core.PlatformSettings,
          Notify.EmailTemplate,
          Core.Reseller,
          Core.ResellerAdmin,
          Notify.Alerts.Preference,
          Core.Tenant
        ],
        into: %{} do
      rows = for row <- Repo.all(schema), do: row |> Map.from_struct() |> Map.drop(@bookkeeping)
      {schema, Enum.sort_by(rows, &inspect(&1[:id] || &1[:plan_id]))}
    end
  end

  @doc "The state of the cell on the directory, for one that is asked again."
  def state, do: HandUp.state()

  defp hash(json), do: :sha256 |> :crypto.hash(json) |> Base.encode16(case: :lower)
end
