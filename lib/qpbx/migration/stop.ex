defmodule QPBX.Migration.Stop do
  @moduledoc """
  In a cell of a directory (`QPBX.Core.Reservations`) an import ends at the first name the directory
  did not reserve because it is away or at a limit: every later one would wait for it as well. The
  report holds what was done until then and `stopped: true`; the same import run again adds the rest.
  """
  alias QPBX.Core.Reservations
  alias QPBX.Migration.Import

  @doc "Runs an import: its report with `stopped`."
  @spec run((-> %{items: [map()]})) :: %{items: [map()], stopped: boolean()}
  def run(import) do
    Map.put(import.(), :stopped, false)
  catch
    {__MODULE__, items} -> %{items: Enum.reverse(items), stopped: true}
  end

  @doc """
  `result`, unless it is such a refusal: then the run ends at the item `kind`, `name`, after `undo` took
  back what was already written of it, or a second run would leave it as it is.
  """
  @spec at(result, map(), atom(), String.t(), (-> term())) :: result when result: term()
  def at(result, st, kind, name, undo \\ fn -> :ok end)

  def at({:error, %Ecto.Changeset{} = cs} = refused, st, kind, name, undo) do
    if Reservations.refusal(cs) in [:unavailable, :limited] do
      undo.()
      why = "the import stopped here, import again to add the rest: #{Import.errors(cs)}"
      throw({__MODULE__, Import.item(st, kind, name, :skipped, [why]).items})
    else
      refused
    end
  end

  def at(result, _st, _kind, _name, _undo), do: result
end
