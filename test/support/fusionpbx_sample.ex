defmodule QPBX.Migration.FusionPBXSample do
  @moduledoc """
  Tests: a FusionPBX domain's export (`.tar.gz`) in the layout `priv/migration/fusionpbx-export.sh`
  writes, made up: the given tables' rows and a few audio files.
  """
  alias QPBX.Migration.FreePBXSample

  @doc "Writes the export with `tables` (name => rows) to a temporary file; returns its path."
  def write!(tables) do
    path = Path.join(System.tmp_dir!(), "fusion-#{System.unique_integer([:positive])}.tar.gz")
    wav = FreePBXSample.wav()

    files =
      [{~c"qpbx-export.json", Jason.encode!(%{source: "fusionpbx", format: 1, domain: "dental"})}] ++
        for({t, rows} <- tables, do: {~c"db/#{t}.json", Jason.encode!(rows)}) ++
        for(
          f <- ~w(voicemail/101/greeting_1.wav music/dental/8000/calm.wav music/jazz/8000/sax.wav
                  recordings/main-menu.wav recordings/spare.wav),
          do: {~c"files/#{f}", wav}
        )

    :ok = :erl_tar.create(String.to_charlist(path), files, [:compressed])
    path
  end
end
