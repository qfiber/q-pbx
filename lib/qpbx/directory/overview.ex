defmodule QPBX.Directory.Overview do
  @moduledoc """
  What the directory's pages show of all cells (G-6), asked of each at that moment (`QPBX.Directory.Questions`). A
  cell is not trusted: one whose answer is not of the shape and size asked for, or that gives a reseller another's
  company, counts as one that did not answer, and the others are shown (`QPBX.Directory.Answer`).
  """
  alias QPBX.Core.Scope
  alias QPBX.Directory
  alias QPBX.Directory.{History, Questions, Resellers}

  @type answer :: %{
          rows: [map()],
          answered: [String.t()],
          silent: [{String.t(), String.t()}]
        }

  @spec companies(Scope.t(), term()) :: answer()
  def companies(scope, by \\ nil), do: collect("companies", asking(scope), by)

  @spec calls(Scope.t(), term()) :: answer()
  def calls(scope, by \\ nil) do
    answer = collect("calls", asking(scope), by)
    %{answer | rows: Enum.sort_by(answer.rows, & &1.started_at, DateTime)}
  end

  @spec history(String.t(), Scope.t(), map(), (map() -> {:ok, map()} | :error), term()) :: map()
  def history(question, scope, params, own, by \\ nil),
    do: History.page(question, Map.merge(params, asking(scope)), own, by)

  @doc "Names of the cells a scope sees."
  @spec cells(Scope.t()) :: [String.t()]
  def cells(%Scope{kind: :platform}), do: Enum.map(Directory.joined_cells(), & &1.name)

  def cells(%Scope{kind: :reseller, reseller_id: id}),
    do: id |> Resellers.cells() |> Enum.map(& &1.name)

  @spec health(term()) :: %{String.t() => {:ok, map()} | {:error, String.t()}}
  def health(by \\ nil),
    do: Map.new(Questions.ask("health", %{}, by), fn {cell, answer} -> {cell.name, answer} end)

  # Never everybody's for a scope that is neither.
  defp asking(%Scope{kind: :platform}), do: %{}
  defp asking(%Scope{kind: :reseller, reseller_id: id}) when is_binary(id), do: %{reseller: id}

  defp collect(question, params, by) do
    answers = Questions.ask(question, params, by)

    %{
      rows: for({cell, {:ok, rows}} <- answers, row <- rows, do: Map.put(row, :cell, cell.name)),
      answered: for({cell, {:ok, _}} <- answers, do: cell.name),
      silent: for({cell, {:error, text}} <- answers, do: {cell.name, text})
    }
  end
end
