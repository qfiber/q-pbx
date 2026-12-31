defmodule QPBX.Moves do
  @moduledoc """
  Public API of the moves area: a company moved from one cell of a directory to another (#10,
  `docs/MOVES.md`). It is brought into the new cell while it goes on working in the old one, then
  paused there for a moment and switched. See
  `lib/qpbx/moves/README.md`.
  """
  use Boundary,
    deps: [
      QPBX.Core,
      QPBX.Directory,
      QPBX.Integrations,
      QPBX.Repo,
      QPBX.Storage,
      QPBX.Telephony
    ],
    exports: [Follow]

  alias QPBX.Moves.{Company, Move, Tables}
  alias QPBX.Repo

  # Of files in one answer, or one that is larger.
  @files_bytes 4_000_000

  @doc """
  In the old cell: what the new one asks with `move`, the move's id, and its certificate (`fingerprint`): `"buckets"` of every
  table, `"rows"` of some of a `table`'s, or `"files"`. Of that company only, and `:not_found` for anyone else.
  **Rows come with their secrets opened, files decrypted**: for the other cell over TLS, never stored or logged.
  """
  @spec answer(String.t(), String.t(), map()) ::
          {:ok, map()} | {:error, :not_found | :other_release | :invalid_request | :storage}
  def answer(fingerprint, question, params) do
    with %Move{organization_id: id} <- leaving(params["move"], fingerprint),
         {:same, true} <- {:same, params["shape"] == Company.shape()} do
      answer_for(id, question, params)
    else
      nil -> {:error, :not_found}
      {:same, false} -> {:error, :other_release}
    end
  end

  defp leaving(id, "" <> _ = fingerprint) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> Repo.get_by(Move, id: id, role: "out", peer_certificate: fingerprint)
      :error -> nil
    end
  end

  defp leaving(_id, _), do: nil

  # Of all tables in one answer: while it is paused, every question counts.
  defp answer_for(id, "buckets", _),
    do: {:ok, %{buckets: Map.new(Tables.copied(), &{&1.name, Company.buckets(id, &1)})}}

  defp answer_for(id, "rows", %{"table" => name, "buckets" => buckets}) do
    with {:ok, table} <- table(name),
         true <- texts?(buckets, 4_096),
         do: {:ok, %{rows: Company.rows(id, table, buckets)}},
         else: (_ -> {:error, :invalid_request})
  end

  defp answer_for(id, "files", %{"keys" => keys}) do
    with true <- texts?(keys, 100),
         {:ok, files, missing} <- Company.files(id, keys, @files_bytes) do
      {:ok,
       %{files: Map.new(files, fn {k, plain} -> {k, Base.encode64(plain)} end), missing: missing}}
    else
      false -> {:error, :invalid_request}
      {:error, _key} -> {:error, :storage}
    end
  end

  defp answer_for(_, _, _), do: {:error, :invalid_request}

  defp table(name) when is_binary(name),
    do: with(:error <- Tables.fetch(name), do: {:error, :invalid_request})

  defp table(_), do: {:error, :invalid_request}

  defp texts?(list, most),
    do:
      is_list(list) and length(list) <= most and
        Enum.all?(list, &(is_binary(&1) and String.valid?(&1)))
end
