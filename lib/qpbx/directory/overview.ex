defmodule QPBX.Directory.Overview do
  @moduledoc """
  What the directory's pages show of all cells (G-6), asked of each at that moment (`QPBX.Directory.Questions`). A
  cell is not trusted: one whose answer is not of the shape and size asked for, or that gives a reseller another's
  company, counts as one that did not answer, and the others are shown. Texts are cut and made one line.
  """
  alias QPBX.Core.Scope
  alias QPBX.Directory.{Cells, Questions}

  @unexpected {:error, "unexpected answer"}
  @most_failing 50
  @highest 1_000_000_000

  @type answer :: %{
          rows: [map()],
          answered: [String.t()],
          silent: [{String.t(), String.t()}]
        }

  @spec companies(Scope.t()) :: answer()
  def companies(scope) do
    answer = collect("companies", asking(scope), &company/2)
    %{answer | rows: Enum.uniq_by(answer.rows, &{&1.cell, &1.id})}
  end

  @spec calls(Scope.t()) :: answer()
  def calls(scope) do
    answer = collect("calls", asking(scope), &call/2)
    %{answer | rows: Enum.sort_by(answer.rows, & &1.started_at, DateTime)}
  end

  @spec health() :: %{String.t() => {:ok, map()} | {:error, String.t()}}
  def health do
    for {cell, answer} <- Questions.ask("health"), into: %{} do
      health = with {:ok, health} <- answer, do: health(health)
      {cell.name, health}
    end
  end

  # Never everybody's for a scope that is neither.
  defp asking(%Scope{kind: :platform}), do: %{}
  defp asking(%Scope{kind: :reseller, reseller_id: id}) when is_binary(id), do: %{reseller: id}

  defp collect(question, params, read) do
    answers =
      for {cell, answer} <- Questions.ask(question, params),
          do: {cell.name, rows(cell.name, answer, question, &read.(&1, params))}

    %{
      rows: for({_, {:ok, rows}} <- answers, row <- rows, do: row),
      answered: for({name, {:ok, _}} <- answers, do: name),
      silent: for({name, {:error, text}} <- answers, do: {name, text})
    }
  end

  defp rows(_cell, {:error, _} = error, _question, _read), do: error

  defp rows(cell, {:ok, answer}, question, read) do
    with %{^question => rows} when is_list(rows) <- answer,
         rows = Enum.map(rows, read),
         false <- nil in rows do
      {:ok, Enum.map(rows, &Map.put(&1, :cell, cell))}
    else
      _ -> @unexpected
    end
  end

  # nil: not a company, or not one it was asked for.
  defp company(
         %{
           "id" => id,
           "name" => name,
           "sip_domain" => domain,
           "reseller_id" => reseller,
           "suspended" => suspended,
           "extensions" => extensions,
           "numbers" => numbers
         } = row,
         params
       )
       when is_binary(name) and is_binary(domain) and is_boolean(suspended) and
              extensions in 0..@highest and numbers in 0..@highest do
    with {:ok, id} <- Ecto.UUID.cast(id),
         {:ok, reseller} <- if(reseller, do: Ecto.UUID.cast(reseller), else: {:ok, nil}),
         true <- Map.get(params, :reseller, reseller) == reseller do
      %{
        id: id,
        name: Cells.line(name),
        sip_domain: Cells.line(domain),
        reseller_id: reseller,
        plan: Cells.line(row["plan"]),
        suspended: suspended,
        extensions: extensions,
        numbers: numbers
      }
    else
      _ -> nil
    end
  end

  defp company(_row, _params), do: nil

  defp call(%{"company" => company, "answered" => answered, "started_at" => at} = row, _params)
       when is_binary(company) and is_boolean(answered) and is_binary(at) do
    # A year that every time zone and date format can show.
    case DateTime.from_iso8601(at) do
      {:ok, %{year: year} = at, _} when year in 2000..2999 ->
        %{
          company: Cells.line(company),
          from: Cells.line(row["from"]),
          to: Cells.line(row["to"]),
          direction: row["direction"],
          answered: answered,
          started_at: at,
          emergency: row["emergency"] == true,
          recording: row["recording"] == true
        }

      _ ->
        nil
    end
  end

  defp call(_row, _params), do: nil

  defp health(%{"status" => status, "failing" => failing, "release" => release, "calls" => calls})
       when status in ~w(ok degraded down) and is_list(failing) and
              length(failing) <= @most_failing and is_binary(release) and calls in 0..@highest do
    if Enum.all?(failing, &is_binary/1),
      do:
        {:ok,
         %{
           status: status,
           failing: Enum.map(failing, &Cells.line/1),
           release: Cells.line(release),
           calls: calls
         }},
      else: @unexpected
  end

  defp health(_), do: @unexpected
end
