defmodule QPBX.OldCell do
  @moduledoc """
  The cell a company leaves, as it answers over HTTPS (`QPBX.Moves.answer/3`), from a copy of the company taken before it was
  removed here: one database cannot hold the company twice. The digests are worked out here a second time, on their own.
  """
  use Boundary, top_level?: true, check: [in: false, out: false]
  @behaviour Plug
  alias QPBX.Moves.{Company, Tables}
  alias QPBX.{Repo, Storage}

  @doc "A company's rows by table, and its files."
  def copy(id) do
    rows =
      for t <- Tables.copied(), into: %{} do
        {t.name, Company.rows(id, t, Map.keys(Company.buckets(id, t)))}
      end

    %{rows: rows, files: Map.new(files(rows), fn k -> {k, elem(Storage.get(k), 1)} end)}
  end

  def files(rows) do
    for t <- Tables.copied(),
        column <- t.files,
        %{"row" => row} <- rows[t.name],
        "" <> _ = key <- [Jason.decode!(row)[column]],
        uniq: true,
        do: key
  end

  @doc "Removes the company here, with its files. By hand: `Core.delete_tenant/2` leaves its numbers and audit entries."
  def leave(tenant, copy) do
    for t <- ~w(inbound_rules dids audit_logs),
        do: Repo.query!("DELETE FROM #{t} WHERE tenant_id = $1", [Ecto.UUID.dump!(tenant.id)])

    Repo.query!("DELETE FROM tenants WHERE id = $1", [Ecto.UUID.dump!(tenant.id)])
    for {key, _} <- copy.files, do: :ok = Storage.delete(key)
    :ok
  end

  @doc """
  Its address, and an agent with the copy (`Agent.update/2` changes it). Each question is sent to the test as `{:asked, question,
  params}`; the line is cut after as many as `left` says for a question.
  """
  def start(copy) do
    {:ok, agent} = Agent.start_link(fn -> Map.put(copy, :left, %{}) end)
    test = self()

    config = Application.get_env(:qpbx, QPBX.Directory)
    # The directory's own certificate goes on being trusted.
    known = if config[:ca_file], do: File.read!(config[:ca_file]), else: ""
    url = QPBX.HttpsReceiver.start({__MODULE__, {test, agent}})
    ca = Application.get_env(:qpbx, QPBX.Integrations)[:ca_file]
    File.write!(ca, known, [:append])
    Application.put_env(:qpbx, QPBX.Directory, Keyword.put(config, :ca_file, ca))
    {url, agent}
  end

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, {test, agent}) do
    {:ok, body, conn} = Plug.Conn.read_body(conn)
    question = List.last(conn.path_info)
    params = Jason.decode!(body)
    send(test, {:asked, question, params})
    state = Agent.get_and_update(agent, &{&1, %{&1 | left: count(&1.left, question)}})
    conn = Plug.Conn.put_resp_content_type(conn, "application/json")

    if state.left[question] != 0,
      do: Plug.Conn.send_resp(conn, 200, Jason.encode!(answer(question, params, state))),
      else: Plug.Conn.send_resp(conn, 500, "{}")
  end

  defp count(left, question), do: Map.replace_lazy(left, question, &(&1 - 1))

  # `other`: a table that is another one each time it is compared.
  defp answer("buckets", _, copy) do
    all = Map.new(Tables.copied(), &{&1.name, buckets(copy.rows[&1.name])})
    digest = md5("#{System.unique_integer()}")

    changed =
      Map.new(all[copy[:other]] || %{}, fn {b, [n, size, _]} -> {b, [n, size, digest]} end)

    %{buckets: if(copy[:other], do: Map.put(all, copy.other, changed), else: all)}
  end

  defp answer("rows", %{"table" => name, "buckets" => buckets}, copy),
    do: %{rows: Enum.filter(copy.rows[name], &(bucket(&1) in buckets))}

  # What it recorded later (`late`: rows by table), each time in full.
  defp answer("late", _, copy),
    do: %{rows: copy[:late] || %{}, until: copy[:until] || "2027-01-01 10:00:00"}

  # Two at a time, as when the first ones are large.
  defp answer("files", %{"keys" => keys}, copy) do
    {here, missing} = Enum.split_with(keys, &is_map_key(copy.files, &1))
    files = for k <- Enum.take(here, 2), into: %{}, do: {k, Base.encode64(copy.files[k])}
    %{files: files, missing: missing}
  end

  def buckets(lines) do
    for {bucket, lines} <- Enum.group_by(lines, &bucket/1), into: %{} do
      hashes = lines |> Enum.map(&md5(&1["row"])) |> Enum.sort() |> Enum.join()
      bytes = lines |> Enum.map(&byte_size(&1["row"])) |> Enum.sum()
      {bucket, [length(lines), bytes, md5(hashes)]}
    end
  end

  defp bucket(line), do: line["row"] |> md5() |> binary_part(0, 3)
  defp md5(text), do: :md5 |> :crypto.hash(text) |> Base.encode16(case: :lower)
end
