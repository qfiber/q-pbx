defmodule QPBX.Directory.Nginx do
  @moduledoc """
  A cell's nginx learns its directory's authority: the app leaves the certificate in a folder, where
  root's `qpbx-directory-authority` (role `nginx`) takes it, checks it and reloads nginx.
  """
  require Logger
  alias QPBX.Directory
  alias QPBX.Directory.{Authority, Membership}

  @key {__MODULE__, :left}

  @doc "Leaves it once after each start of the app and when it changes; without the folder nothing."
  @spec leave() :: :ok
  def leave do
    with dir when is_binary(dir) <- System.get_env("QPBX_DIRECTORY_AUTHORITY_DIR"),
         %Membership{authority: authority} <- Membership.get(),
         true <- authority != :persistent_term.get(@key, nil) and not foreign?(authority) do
      case put(dir, :public_key.pem_encode([{:Certificate, authority, :not_encrypted}])) do
        :ok -> :persistent_term.put(@key, authority)
        {:error, e} -> Logger.warning("directory: no authority for nginx: #{inspect(e)}")
      end
    end

    :ok
  end

  # On a directory nginx checks the cells against its own.
  defp foreign?(authority),
    do: Directory.enabled?() and authority != Authority.get().certificate

  # sobelow_skip ["Traversal.FileModule"]
  # The folder comes from the operator's configuration; the names are fixed.
  defp put(dir, pem) do
    tmp = Path.join(dir, ".authority.tmp")
    with :ok <- File.write(tmp, pem), do: File.rename(tmp, Path.join(dir, "authority.pem"))
  end
end
