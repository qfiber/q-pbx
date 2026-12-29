defmodule QPBX.Directory.Overview do
  @moduledoc """
  What the directory's pages show of all cells (G-6), asked of each at that moment (`QPBX.Directory.Questions`). A
  cell is not trusted: one whose answer is not of the shape and size asked for, or that gives a reseller another's
  company, counts as one that did not answer, and the others are shown (`QPBX.Directory.Answer`).
  """
  alias QPBX.Core.Scope
  alias QPBX.Directory.Questions

  @type answer :: %{
          rows: [map()],
          answered: [String.t()],
          silent: [{String.t(), String.t()}]
        }

  @spec companies(Scope.t()) :: answer()
  def companies(scope), do: collect("companies", asking(scope))

  @spec calls(Scope.t()) :: answer()
  def calls(scope) do
    answer = collect("calls", asking(scope))
    %{answer | rows: Enum.sort_by(answer.rows, & &1.started_at, DateTime)}
  end

  @spec health() :: %{String.t() => {:ok, map()} | {:error, String.t()}}
  def health, do: Map.new(Questions.ask("health"), fn {cell, answer} -> {cell.name, answer} end)

  # Never everybody's for a scope that is neither.
  defp asking(%Scope{kind: :platform}), do: %{}
  defp asking(%Scope{kind: :reseller, reseller_id: id}) when is_binary(id), do: %{reseller: id}

  defp collect(question, params) do
    answers = Questions.ask(question, params)

    %{
      rows: for({cell, {:ok, rows}} <- answers, row <- rows, do: Map.put(row, :cell, cell.name)),
      answered: for({cell, {:ok, _}} <- answers, do: cell.name),
      silent: for({cell, {:error, text}} <- answers, do: {cell.name, text})
    }
  end
end
