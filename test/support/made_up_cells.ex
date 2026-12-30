defmodule QPBX.MadeUpCells do
  @moduledoc "Cells of this directory (`DirectoryNginx.setup_directory/0`) that answer its questions as a test says."
  use Boundary, top_level?: true, check: [in: false, out: false]
  alias QPBX.{Directory, DirectoryNginx, Repo}

  @april ~D[2026-04-01]

  defmodule Answering do
    @moduledoc false
    @behaviour Plug
    import Plug.Conn

    @impl true
    def init(opts), do: opts

    @impl true
    def call(conn, {test, answers}) do
      ["cells", name, "cell", question] = conn.path_info
      {:ok, body, conn} = read_body(conn)
      body = Jason.decode!(body)
      send(test, {:asked, name, question, body})
      conn = put_resp_content_type(conn, "application/json")

      case answers[name].(question, body) do
        {status, text} -> send_resp(conn, status, text)
        answer -> send_resp(conn, 200, Jason.encode!(answer))
      end
    end
  end

  @doc "Cells by name with what each answers to a question and its body (`{status, text}`, or what becomes JSON), all on one server; each question is sent to the test as `{:asked, cell, question, body}`."
  def cells(answers) do
    url = DirectoryNginx.start({Answering, {self(), answers}})
    for {name, _} <- answers, do: cell(name, url <> "/cells/" <> name)
  end

  @doc "A company's day as a cell gives it."
  def day(plan, day, attrs) do
    Map.merge(
      %{
        tenant_id: Ecto.UUID.generate(),
        day: day,
        tenant_name: "Dental",
        reseller_id: nil,
        plan_id: plan.id,
        extensions: 3,
        suspended: false,
        seconds: %{"local" => 61}
      },
      attrs
    )
  end

  @doc "A company's April 2026, or `range` of it."
  def month(plan, attrs, range \\ 0..29) do
    id = Ecto.UUID.generate()
    for n <- range, do: day(plan, Date.add(@april, n), Map.put_new(attrs, :tenant_id, id))
  end

  @doc "What such a cell answers to `days`: whole days of what it holds, a week at most."
  def holds(days, attrs \\ %{}) do
    fn "days", %{"from" => from, "to" => to} ->
      [from, to] = Enum.map([from, to], &Date.from_iso8601!/1)
      last = Enum.min([to, Date.add(from, 6)], Date)

      %{
        since: @april,
        through: Enum.max([last, Date.add(from, -1)], Date),
        days: Enum.filter(days, &(&1.day in Date.range(from, last, 1))),
        own: [],
        approved: [],
        discounts: []
      }
      |> Map.merge(attrs)
    end
  end

  @doc "`cells/1`, joined on 10 April 2026."
  def joined(answers, at \\ ~U[2026-04-10 08:00:00Z]) do
    for cell <- cells(answers), do: cell |> Ecto.Changeset.change(joined_at: at) |> Repo.update!()
  end

  @doc "A joined cell at `address`."
  def cell(name, address) do
    {:ok, cell, _} =
      Directory.invite_cell(%{name: name, address: "https://#{name}.test"}, {:system, "t"})

    cell
    |> Ecto.Changeset.change(
      fingerprint: name,
      joined_at: DateTime.utc_now(:second),
      address: address
    )
    |> Repo.update!()
  end
end
