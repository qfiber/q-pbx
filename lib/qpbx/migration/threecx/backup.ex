defmodule QPBX.Migration.ThreeCX.Backup do
  @moduledoc """
  Reads a 3CX version 20 backup (the `.zip` its Backup page makes, without a password) through
  `QPBX.Migration.Archive`: `<digits>Db.xml` (the settings), the recordings in `httpprompts/`
  and the voicemail greetings in `vmailprompts/<extension>/`. Nothing else of it is read: not
  its call records, certificates, keys or licence tables.

  `read(path)` gives `{:ok, %{root, prompts, greetings}}` (`root`: `ThreeCX.Xml`; `prompts`:
  file => WAV; `greetings`: extension => WAV, the one played in every status) or `{:error,
  reason}`: `:not_a_backup`, `:encrypted`, `{:threecx_version, version}`, `{:too_large, name}`.
  """
  alias QPBX.Migration.Archive
  alias QPBX.Migration.ThreeCX.Xml

  @db ~r/\A\d+Db\.xml\z/
  @wanted ~r{\A(httpprompts/[^/]+\.wav|vmailprompts/\d+/[^/]+\.(wav|xml))\z}

  def read(path) do
    with {:ok, entries} <- Archive.entries(path),
         {:ok, {db, _} = main} <- settings(entries),
         wanted = Enum.filter(entries, &(elem(&1, 0) =~ @wanted and Archive.fits?(&1))),
         {:ok, files} <- unlocked(Archive.read(path, [main | wanted])),
         {:ok, root} <- Xml.parse(files[db]),
         :ok <- version(Xml.text(root, ["header", "version"])) do
      {:ok,
       %{
         root: root,
         prompts: for({"httpprompts/" <> f, wav} <- files, into: %{}, do: {f, wav}),
         greetings: greetings(files)
       }}
    end
  end

  defp settings(entries) do
    case Enum.find(entries, &(elem(&1, 0) =~ @db)) do
      nil -> {:error, :not_a_backup}
      entry -> {:ok, entry}
    end
  end

  # A backup made with a password lists its files but does not give them.
  defp unlocked({:error, {:too_large, _}} = error), do: error
  defp unlocked({:error, _}), do: {:error, :encrypted}
  defp unlocked(ok), do: ok

  defp version("20." <> _), do: :ok
  defp version(v), do: {:error, {:threecx_version, v}}

  # `greetings.xml` names each status' file; "default" is the one for every status.
  defp greetings(files) do
    for {name, xml} <- files,
        [_, ext] <- [Regex.run(~r{\Avmailprompts/(\d+)/greetings\.xml\z}, name)],
        {:ok, root} <- [Xml.parse(xml)],
        %{attrs: %{"profile" => "default", "file" => file}} <- Xml.all(root, ["greeting"]),
        wav = files["vmailprompts/#{ext}/#{file}"],
        into: %{},
        do: {ext, wav}
  end
end
