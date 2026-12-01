defmodule QPBX.Migration.FreePBX.Backup do
  @moduledoc """
  Reads a FreePBX 15-17 backup (`.tar.gz` from its Backup module) without unpacking it: the
  archive is listed, and only what the importer uses is read into memory (no path from the
  archive ever reaches the disk): the module data (`modulejson/<Module>.json`), the devices
  dump (`files/tmp/Devices_dump/Devices.sql`), `voicemail.conf`, system recordings
  (`.../sounds/<lang>/custom/*.wav`) and voicemail greetings
  (`.../voicemail/default/<box>/{unavail,busy,temp}.wav`). CDR and CEL dumps are never read.

  `read(path)` gives `{:ok, %{json, devices_sql, voicemail_conf, sounds, greetings, version}}`
  or `{:error, reason}` (`:not_a_backup`, `{:too_large, name}`, the archive's error).
  """

  @modules ~w(Core Ringgroups Ivr Recordings Timeconditions Voicemail Findmefollow Callwaiting
              Callforward)
  @max_file 20 * 1024 * 1024
  @max_total 150 * 1024 * 1024

  # sobelow_skip ["DOS.Tar"]
  # Sizes are checked from the listing before anything is read, and only chosen entries are
  # read, into memory (nothing is written).
  def read(path) do
    with {:ok, table} <- :erl_tar.table(String.to_charlist(path), [:compressed, :verbose]),
         entries = for({name, :regular, size, _, _, _, _} <- table, do: {to_string(name), size}),
         wanted = Enum.filter(entries, fn {n, _} -> wanted?(n) end),
         true <-
           Enum.any?(wanted, fn {n, _} -> n == "modulejson/Core.json" end) ||
             {:error, :not_a_backup},
         :ok <- sizes(wanted),
         {:ok, files} <-
           :erl_tar.extract(String.to_charlist(path), [
             :compressed,
             :memory,
             {:files, Enum.map(wanted, fn {n, _} -> String.to_charlist(n) end)}
           ]) do
      {:ok, assemble(Map.new(files, fn {n, bin} -> {to_string(n), bin} end))}
    end
  end

  defp wanted?(name) do
    String.match?(name, ~r{\Amodulejson/(#{Enum.join(@modules, "|")})\.json\z}) or
      name in ["files/tmp/Devices_dump/Devices.sql", "files/etc/asterisk/voicemail.conf"] or
      String.match?(name, ~r{\Afiles/var/lib/asterisk/sounds/[a-z_A-Z]+/custom/[^/]+\.wav\z}) or
      String.match?(
        name,
        ~r{\Afiles/var/spool/asterisk/voicemail/default/\d+/(unavail|busy|temp)\.wav\z}
      )
  end

  defp sizes(wanted) do
    case Enum.find(wanted, fn {_, s} -> s > @max_file end) do
      {name, _} ->
        {:error, {:too_large, name}}

      nil ->
        if Enum.sum(Enum.map(wanted, &elem(&1, 1))) > @max_total,
          do: {:error, {:too_large, "backup"}},
          else: :ok
    end
  end

  defp assemble(files) do
    json =
      for {"modulejson/" <> rest, bin} <- files, into: %{} do
        {String.replace_suffix(rest, ".json", ""), Jason.decode!(bin)}
      end

    # "custom/<name>" (as recordings name their file) => WAV, the first language found.
    sounds =
      Enum.reduce(files, %{}, fn {name, bin}, acc ->
        case Regex.run(~r{/sounds/[^/]+/(custom/[^/]+)\.wav\z}, name) do
          [_, file] -> Map.put_new(acc, file, bin)
          _ -> acc
        end
      end)

    greetings =
      for {name, bin} <- files,
          [_, box, kind] <- [
            Regex.run(~r{/voicemail/default/(\d+)/(unavail|busy|temp)\.wav\z}, name)
          ],
          into: %{},
          do: {{box, kind}, bin}

    %{
      json: json,
      version: get_in(json, ["Core", "pbx_version"]),
      devices_sql: files["files/tmp/Devices_dump/Devices.sql"] || "",
      voicemail_conf: files["files/etc/asterisk/voicemail.conf"] || "",
      sounds: sounds,
      greetings: greetings
    }
  end
end
