defmodule QPBX.Release.Directory do
  @moduledoc """
  The directory's commands of `QPBX.Release` (#9), run in the running app through `bin/qpbx rpc`:
  an error is printed and returned, never `fail/1`, whose halt would stop the app.
  """
  alias QPBX.Directory

  @actor {:system, "cli"}

  @doc false
  def invite(name, address, same \\ nil) do
    with :ok <- on_directory() do
      case Directory.invite_cell(%{name: name, address: address}, @actor, same == :same_cell) do
        {:ok, _cell, token} ->
          IO.puts(token)

        {:error, {:removed, names}} ->
          error(
            "#{name} is a removed cell that holds #{names} names. If this is the same cell, add " <>
              ":same_cell as the third argument: once it has joined, its first comparison frees " <>
              "every name that is not on its list. If it is another one, choose another name"
          )

        {:error, cs} ->
          error(inspect(cs.errors))
      end
    end
  end

  @doc false
  def cells do
    with :ok <- on_directory() do
      Enum.each(Directory.list_cells(), fn c ->
        IO.puts(
          "#{c.name}\t#{c.address}\t#{state(c)}\tholds #{c.entries} names\t" <>
            "last seen #{c.last_seen_at || "never"}#{refused(c)}"
        )
      end)
    end
  end

  defp refused(%{settings_error: nil}), do: ""
  defp refused(c), do: "\n\tsettings refused: #{c.settings_error}"

  defp state(%{removed_at: %DateTime{} = at, token_hash: nil}), do: "removed #{at}"

  defp state(%{removed_at: %DateTime{} = at} = c),
    do: "removed #{at}, invited until #{c.token_expires_at}"

  defp state(%{joined_at: nil} = c), do: "invited until #{c.token_expires_at}"
  defp state(c), do: "joined #{c.joined_at}"

  @doc false
  def remove(name) do
    with :ok <- on_directory() do
      case Directory.remove_cell(name, @actor) do
        {:ok, cell} ->
          IO.puts(
            "removed #{name}, which keeps its #{cell.entries} names. The months it had not given all days of are billed " <>
              "there, once it has left too (directory_leave)"
          )

        {:error, :not_found} ->
          error("no cell #{name}")
      end
    end
  end

  @doc false
  def release(name) do
    with :ok <- on_directory() do
      case Directory.release_cell(name, @actor) do
        {:ok, cell} -> IO.puts("freed the #{cell.entries} names of #{name}")
        {:error, :not_found} -> error("no cell #{name}")
        {:error, :not_removed} -> error("#{name} is not removed")
      end
    end
  end

  @doc false
  def join(address) do
    # From standard input: arguments show in the process list and in sudo's log.
    with token when is_binary(token) <- IO.gets("Token: "),
         {:ok, m} <- Directory.join(address, String.trim(token), @actor) do
      IO.puts("joined #{m.address}")
    else
      {:error, reason} when is_binary(reason) -> error(reason)
      _ -> error("no token given")
    end
  end

  @doc false
  def leave do
    case Directory.leave(@actor) do
      {:ok, address} ->
        IO.puts(
          "left #{address}. Its plans, prices, number formats and classes, limits and emails are this cell's own now. " <>
            "It makes its statements itself again, from this month on. " <>
            "The names stay as they are; the directory keeps them for this cell until directory_remove and directory_release there"
        )

      {:error, text} ->
        error(text)
    end
  end

  @doc false
  def status do
    case Directory.membership() do
      nil ->
        IO.puts("in no directory")

      m ->
        IO.puts("directory\t#{m.address}")
        IO.puts("last success\t#{m.last_success_at || "never"}")

        IO.puts(
          "last error\t#{if m.last_error, do: "#{m.last_error_at} #{m.last_error}", else: "none"}"
        )

        IO.puts("settings copied\t#{m.settings_at || "never"}")

        IO.puts(
          "settings error\t#{if m.settings_error, do: "#{m.settings_error_at} #{m.settings_error}", else: "none"}"
        )

        IO.puts("names compared\t#{m.reconciled_at || "never"}")
        IO.puts("names another cell has\t#{m.conflict_count}")
        for %{"kind" => kind, "value" => value} <- m.conflicts, do: IO.puts("\t#{kind}\t#{value}")
        :ok
    end
  end

  defp on_directory,
    do: if(Directory.enabled?(), do: :ok, else: error("this installation is not the directory"))

  defp error(text) do
    IO.puts("error: " <> text)
    {:error, text}
  end
end
