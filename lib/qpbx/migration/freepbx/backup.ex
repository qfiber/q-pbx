defmodule QPBX.Migration.FreePBX.Backup do
  @moduledoc """
  Reads a FreePBX 15-17 backup (`.tar.gz` from its Backup module) without unpacking it: the
  archive is listed, and only what the importer uses is read into memory (no path from the
  archive ever reaches the disk): the module data (`modulejson/<Module>.json`), the devices
  dump (`files/tmp/Devices_dump/Devices.sql`), `voicemail.conf`, system recordings
  (`.../sounds/<lang>/custom/*.wav`) and voicemail greetings
  (`.../voicemail/default/<box>/{unavail,busy,temp}.wav`), and music on hold
  (`.../moh/[<class>/]<track>.<format>`: one format per track, WAV, 16 kHz linear, mu-law or
  A-law in that order of preference, the raw ones made 16-bit WAV; tracks that would pass a
  prompt's limit, and past 40 MB of music in all, left out). CDR and CEL dumps are never read.

  `read(path)` gives `{:ok, %{json, devices_sql, voicemail_conf, sounds, greetings, music,
  version}}` (`music`: class => [{track, wav}], FreePBX's main class is "default") or
  `{:error, reason}` (`:not_a_backup`, `:legacy_backup` for FreePBX 13 and 14's Backup & Restore,
  `{:too_large, name}`, the archive's error).
  """

  @modules ~w(Core Ringgroups Ivr Announcement Recordings Timeconditions Voicemail Findmefollow
              Callwaiting Callforward Donotdisturb Queues Conferences Paging Daynight Miscdests
              Blacklist Contactmanager Parking)
  @max_file 20 * 1024 * 1024
  @max_total 150 * 1024 * 1024
  # Music: a track at most what a prompt takes (the platform's limit), all a share of the total.
  @max_music 40 * 1024 * 1024
  @music ~r{\Afiles/var/lib/asterisk/moh/(?:([^/.][^/]*)/)?([^/]+)\.(wav|sln16|ulaw|alaw)\z}
  @music_formats ~w(wav sln16 ulaw alaw)

  # sobelow_skip ["DOS.Tar"]
  # Sizes are checked from the listing before anything is read, and only chosen entries are
  # read, into memory (nothing is written).
  def read(path) do
    with {:ok, table} <- :erl_tar.table(String.to_charlist(path), [:compressed, :verbose]),
         entries = for({name, :regular, size, _, _, _, _} <- table, do: {to_string(name), size}),
         wanted = Enum.filter(entries, fn {n, _} -> wanted?(n) end) ++ music(entries),
         :ok <- kind(entries),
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

  # FreePBX 15 and later write each module's data as `modulejson/<Module>.json`; 13 and 14's
  # Backup & Restore wrote a `manifest` and MySQL dumps instead, which this does not read.
  defp kind(entries) do
    names = Enum.map(entries, &elem(&1, 0))

    cond do
      "modulejson/Core.json" in names ->
        :ok

      Enum.any?(names, &String.match?(&1, ~r{\A(\./)?(manifest|mysql-\d+\.sql)\z})) ->
        {:error, :legacy_backup}

      true ->
        {:error, :not_a_backup}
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

  # One file per track (the preferred format), small enough, until the music budget is spent.
  defp music(entries) do
    max = QPBX.Core.max_upload(:audio)

    entries
    |> Enum.flat_map(fn {n, size} -> music_file(Regex.run(@music, n), n, size, max) end)
    |> Enum.group_by(&elem(&1, 0))
    |> Enum.map(fn {_, files} -> Enum.min_by(files, &elem(&1, 1)) end)
    |> Enum.sort_by(&elem(&1, 2))
    |> Enum.reduce({[], 0}, fn {_, _, n, size}, {acc, total} ->
      if total + size <= @max_music, do: {[{n, size} | acc], total + size}, else: {acc, total}
    end)
    |> elem(0)
  end

  defp music_file([_, class, track, fmt], n, size, max) do
    if size * growth(fmt) <= max,
      do: [{{class, track}, Enum.find_index(@music_formats, &(&1 == fmt)), n, size}],
      else: []
  end

  defp music_file(_, _, _, _), do: []

  # G.711 doubles when decoded to 16-bit samples.
  defp growth(fmt) when fmt in ~w(ulaw alaw), do: 2
  defp growth(_), do: 1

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
      greetings: greetings,
      music: music_tracks(files)
    }
  end

  defp music_tracks(files) do
    for {name, bin} <- files, [_, class, track, fmt] <- [Regex.run(@music, name)], reduce: %{} do
      acc ->
        class = if class == "", do: "default", else: class
        Map.update(acc, class, [{track, wav(fmt, bin)}], &[{track, wav(fmt, bin)} | &1])
    end
    |> Map.new(fn {class, tracks} -> {class, Enum.sort(tracks)} end)
  end

  # G.711 sample => 16-bit linear (ITU-T G.711 decoding).
  @ulaw List.to_tuple(
          for b <- 0..255 do
            u = Bitwise.bxor(b, 0xFF)
            e = Bitwise.band(u, 0x70) |> Bitwise.bsr(4)
            s = Bitwise.bsl(Bitwise.bsl(Bitwise.band(u, 0x0F), 3) + 0x84, e) - 0x84
            if Bitwise.band(u, 0x80) != 0, do: -s, else: s
          end
        )
  @alaw List.to_tuple(
          for b <- 0..255 do
            a = Bitwise.bxor(b, 0x55)
            e = Bitwise.band(a, 0x70) |> Bitwise.bsr(4)
            m = Bitwise.band(a, 0x0F) |> Bitwise.bsl(4)
            s = if e == 0, do: m + 8, else: Bitwise.bsl(m + 0x108, e - 1)
            if Bitwise.band(a, 0x80) != 0, do: s, else: -s
          end
        )

  @doc false
  # Asterisk's raw formats (mono, headerless) as 16-bit PCM WAV, which plays everywhere.
  def wav("wav", bin), do: bin
  def wav("sln16", bin), do: pcm_wav(bin, 16_000)
  def wav("ulaw", bin), do: pcm_wav(decode(bin, @ulaw), 8000)
  def wav("alaw", bin), do: pcm_wav(decode(bin, @alaw), 8000)

  defp decode(bin, table),
    do: for(<<b <- bin>>, into: <<>>, do: <<elem(table, b)::little-signed-16>>)

  defp pcm_wav(data, rate) do
    "RIFF" <>
      <<36 + byte_size(data)::little-32>> <>
      "WAVEfmt " <>
      <<16::little-32, 1::little-16, 1::little-16, rate::little-32, rate * 2::little-32,
        2::little-16,
        16::little-16>> <>
      "data" <> <<byte_size(data)::little-32>> <> data
  end
end
