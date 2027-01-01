defmodule QPBX.Storage do
  @moduledoc """
  Public API of the storage area: files (voicemail, recordings, faxes, prompts) encrypted at
  rest through a `QPBX.Storage.Backend` (local disk, or S3). Each file has its own
  random data key (AES-256-GCM); the data key is wrapped by the master key (`QPBX.Core.Vault`)
  and kept in the file's header, so a file key (its path) is all a table stores.
  See `lib/qpbx/storage/README.md`.
  """
  use Boundary, deps: [QPBX.Core], exports: []

  alias QPBX.Core.Vault
  alias QPBX.Storage.{Local, S3}

  @magic "QPS1"
  @areas ~w(voicemail recordings faxes prompts brand)
  @key_format ~r/\A(voicemail|recordings|faxes|prompts|brand)\/\d{4}\/\d{2}\/[0-9a-f-]{36}\z/

  @doc "Encrypts and stores `plain`; returns the file key."
  def put(area, plain) when area in @areas and is_binary(plain) do
    %Date{year: y, month: m} = Date.utc_today()
    write(Path.join([area, "#{y}", pad(m), Ecto.UUID.generate()]), plain)
  end

  @doc "The same under the key a file has already: one that comes from another cell."
  @spec put_as(String.t(), binary()) :: {:ok, String.t()} | {:error, term()}
  def put_as(key, plain) when is_binary(plain),
    do: with(:ok <- valid_key(key), do: write(key, plain))

  defp write(key, plain) do
    data_key = :crypto.strong_rand_bytes(32)
    iv = :crypto.strong_rand_bytes(12)
    {cipher, tag} = :crypto.crypto_one_time_aead(:aes_256_gcm, data_key, iv, plain, @magic, true)
    wrapped = Vault.encrypt!(data_key)
    blob = [@magic, <<byte_size(wrapped)::16>>, wrapped, iv, tag, cipher]

    case backend().write(key, blob) do
      :ok -> {:ok, key}
      error -> error
    end
  end

  @doc "The decrypted contents of a stored file."
  def get(key) do
    with :ok <- valid_key(key),
         {:ok, blob} <- read(key) do
      decrypt(blob)
    end
  end

  @doc """
  Decrypts a stored file into the private temporary folder (for FreeSWITCH to play) and returns
  its path; the caller deletes it when done (`discard/1`).
  """
  # sobelow_skip ["Traversal.FileModule"]
  # The path is ours: the configured folder and a fresh UUID (extension: a stored format).
  def decrypt_to_temp(key, extension) do
    with {:ok, plain} <- get(key) do
      path = Path.join(temp_dir(), "#{Ecto.UUID.generate()}.#{extension}")
      File.mkdir_p!(temp_dir())
      File.write!(path, plain)
      {:ok, path}
    end
  end

  @doc "Removes a temporary plain file (never one outside the temporary folder)."
  # sobelow_skip ["Traversal.FileModule"]
  def discard(path) do
    if Path.dirname(Path.expand(path)) == Path.expand(temp_dir()), do: File.rm(path)
    :ok
  end

  def delete(key) do
    with :ok <- valid_key(key), :ok <- backend().delete(key), do: Local.delete(key)
  end

  @doc """
  Copies this server's files to S3, once it is the backend (a server that grew into a cell);
  each is removed here after it was read back whole. Safe to run again; one at a time (a second
  waits for the first).
  """
  @spec move_to_s3() :: %{moved: non_neg_integer(), failed: non_neg_integer()}
  def move_to_s3 do
    :global.trans({__MODULE__, self()}, &move_all/0, [node()])
  end

  defp move_all do
    root = config(:root)

    results =
      for area <- @areas,
          path <- Path.wildcard(Path.join([root, area, "*", "*", "*"])),
          key = Path.relative_to(path, root),
          valid_key(key) == :ok,
          do: move(key)

    %{moved: Enum.count(results, &(&1 == :ok)), failed: Enum.count(results, &(&1 != :ok))}
  end

  defp move(key) do
    case Local.read(key) do
      {:ok, blob} -> move(key, blob)
      # Gone since it was listed: nothing was written, and S3 may hold the only copy.
      {:error, :enoent} -> :ok
      _ -> :error
    end
  end

  defp move(key, blob) do
    with :ok <- S3.write(key, blob),
         {:ok, ^blob} <- S3.read(key) do
      # Only its owner's delete/1 takes the local copy while we hold the lock: ours came after it.
      if Local.read(key) == {:error, :enoent}, do: S3.delete(key), else: Local.delete(key)
    else
      _ -> :error
    end
  end

  # Files from before S3 stay readable until move_to_s3/0 has moved them.
  defp read(key) do
    case backend().read(key) do
      {:error, :enoent} -> Local.read(key)
      other -> other
    end
  end

  @doc "Where plain media lives briefly (tmpfs on servers, shared with FreeSWITCH)."
  def temp_dir, do: config(:temp_dir)

  defp decrypt(
         <<@magic, len::16, wrapped::binary-size(len), iv::binary-12, tag::binary-16,
           cipher::binary>>
       ) do
    with {:ok, data_key} <- Vault.decrypt(wrapped),
         plain when is_binary(plain) <-
           :crypto.crypto_one_time_aead(:aes_256_gcm, data_key, iv, cipher, @magic, tag, false) do
      {:ok, plain}
    else
      _ -> {:error, :corrupt}
    end
  end

  defp decrypt(_), do: {:error, :corrupt}

  @doc "The free part of the disk the files are on, in percent; `:no_disk` for an outside store."
  @spec free_percent() :: {:ok, non_neg_integer()} | {:error, String.t()} | :no_disk
  def free_percent,
    do: if(backend() == Local, do: QPBX.Core.free_percent(config(:root)), else: :no_disk)

  # Keys are ours (area/year/month/uuid); anything else is refused, so no path escapes the root.
  defp valid_key(key) do
    if is_binary(key) and Regex.match?(@key_format, key),
      do: :ok,
      else: {:error, :bad_key}
  end

  defp pad(n), do: String.pad_leading("#{n}", 2, "0")
  defp backend, do: config(:backend)
  defp config(k), do: Application.fetch_env!(:qpbx, __MODULE__) |> Keyword.fetch!(k)
end
