defmodule QPBX.Migration.FusionPBX.Export do
  @moduledoc """
  Reads what `priv/migration/fusionpbx-export.sh` wrote for one FusionPBX domain (a `.tar.gz`,
  through `QPBX.Migration.Archive`, nothing unpacked): `qpbx-export.json` (what it is),
  `db/<table>.json` (the domain's rows of each table, as PostgreSQL writes them), and the
  domain's files: `files/recordings/<name>.wav`, `files/voicemail/<box>/greeting_<n>.wav` and
  `files/music/<category>/<rate>/<track>.wav` (one rate per track, the lowest; tracks past a
  prompt's limit, and past 40 MB of music in all, left out).

  `read(path)` gives `{:ok, %{meta, tables, recordings, greetings, music}}` (`tables`: name =>
  rows; `greetings`: {box, n} => WAV; `music`: category => [{track, wav}]) or `{:error, reason}`
  (`:not_an_export`, `{:too_large, name}`, the archive's error).
  """
  alias QPBX.Migration.Archive

  @meta "qpbx-export.json"
  @max_music 40 * 1024 * 1024
  @music ~r{\Afiles/music/([^/]+)/(\d+)/([^/]+)\.wav\z}

  def read(path) do
    with {:ok, entries} <- Archive.entries(path),
         true <- Enum.any?(entries, &(elem(&1, 0) == @meta)) || {:error, :not_an_export},
         wanted =
           Enum.filter(entries, &(wanted?(elem(&1, 0)) and Archive.fits?(&1))) ++ music(entries),
         {:ok, files} <- Archive.read(path, wanted),
         {:ok, %{"source" => "fusionpbx"} = meta} <- Jason.decode(files[@meta]) do
      {:ok, assemble(meta, files)}
    else
      {:ok, _other} -> {:error, :not_an_export}
      {:error, %Jason.DecodeError{}} -> {:error, :not_an_export}
      error -> error
    end
  end

  defp wanted?(name) do
    name == @meta or String.match?(name, ~r{\Adb/v_[a-z_]+\.json\z}) or
      String.match?(name, ~r{\Afiles/recordings/[^/]+\.wav\z}) or
      String.match?(name, ~r{\Afiles/voicemail/[^/]+/greeting_\d+\.wav\z})
  end

  # Per track the lowest rate, small enough, until the music budget is spent.
  defp music(entries) do
    max = QPBX.Core.max_upload(:audio)

    entries
    |> Enum.flat_map(fn {n, size} ->
      case Regex.run(@music, n) do
        [_, cat, rate, track] when size <= max ->
          [{{cat, track}, String.to_integer(rate), n, size}]

        _ ->
          []
      end
    end)
    |> Enum.group_by(&elem(&1, 0))
    |> Enum.map(fn {_, files} -> Enum.min_by(files, &elem(&1, 1)) end)
    |> Enum.sort_by(&elem(&1, 2))
    |> Enum.reduce({[], 0}, fn {_, _, n, size}, {acc, total} ->
      if total + size <= @max_music, do: {[{n, size} | acc], total + size}, else: {acc, total}
    end)
    |> elem(0)
  end

  defp assemble(meta, files) do
    %{
      meta: meta,
      tables:
        for(
          {"db/" <> t, bin} <- files,
          into: %{},
          do: {String.replace_suffix(t, ".json", ""), Jason.decode!(bin)}
        ),
      recordings: for({"files/recordings/" <> name, bin} <- files, into: %{}, do: {name, bin}),
      greetings:
        for(
          {name, bin} <- files,
          [_, box, n] <- [Regex.run(~r{\Afiles/voicemail/([^/]+)/greeting_(\d+)\.wav\z}, name)],
          into: %{},
          do: {{box, n}, bin}
        ),
      music:
        for {name, bin} <- files,
            [_, cat, _rate, track] <- [Regex.run(@music, name)],
            reduce: %{} do
          acc -> Map.update(acc, cat, [{track, bin}], &[{track, bin} | &1])
        end
        |> Map.new(fn {cat, tracks} -> {cat, Enum.sort(tracks)} end)
    }
  end
end
