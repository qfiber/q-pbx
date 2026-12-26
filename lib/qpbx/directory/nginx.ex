defmodule QPBX.Directory.Nginx do
  @moduledoc """
  A cell's nginx learns its directory's authority: the app leaves the certificate in a folder, where
  root's `qpbx-directory-authority` (role `nginx`) takes it, checks it and reloads nginx. In no directory
  it leaves the word `none`, and nginx trusts none any more.
  """
  require Logger
  alias QPBX.Directory
  alias QPBX.Directory.{Authority, Membership}

  @key {__MODULE__, :left}
  @again_after 3600
  @none "none\n"

  @doc """
  Leaves it after each start of the app, when it changes, and every hour, since root's job may have
  failed; without the folder nothing.
  """
  @spec leave() :: :ok
  def leave do
    with dir when is_binary(dir) <- Application.get_env(:qpbx, Directory, [])[:authority_dir],
         authority = with(%Membership{authority: a} <- Membership.get(), do: a),
         true <- not left?(authority) and not foreign?(authority) do
      case put(dir, pem(authority)) do
        :ok -> :persistent_term.put(@key, {authority, now()})
        {:error, e} -> Logger.warning("directory: no authority for nginx: #{inspect(e)}")
      end
    end

    :ok
  end

  defp pem(nil), do: @none
  defp pem(authority), do: :public_key.pem_encode([{:Certificate, authority, :not_encrypted}])

  defp left?(authority) do
    case :persistent_term.get(@key, nil) do
      {^authority, at} -> now() - at < @again_after
      _ -> false
    end
  end

  defp now, do: System.monotonic_time(:second)

  # On a directory nginx checks the cells against its own.
  defp foreign?(nil), do: Directory.enabled?()

  defp foreign?(authority),
    do: Directory.enabled?() and authority != Authority.get().certificate

  # sobelow_skip ["Traversal.FileModule"]
  # The folder comes from the operator's configuration; the names are fixed.
  defp put(dir, pem) do
    tmp = Path.join(dir, ".authority.tmp")
    with :ok <- File.write(tmp, pem), do: File.rename(tmp, Path.join(dir, "authority.pem"))
  end
end
