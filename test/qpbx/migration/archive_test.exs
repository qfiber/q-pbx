defmodule QPBX.Migration.ArchiveTest do
  use QPBX.DataCase, async: true
  alias QPBX.Migration.Archive

  test "a recording larger than a prompt may be is left out; data files always read" do
    max = QPBX.Core.max_upload(:audio)
    assert Archive.fits?({"files/recordings/hello.wav", max})
    refute Archive.fits?({"files/recordings/long.wav", max + 1})
    assert Archive.fits?({"modulejson/Core.json", max + 1})
  end

  test "an archive with one oversized recording still reads the rest" do
    path = Path.join(System.tmp_dir!(), "fits-#{System.unique_integer([:positive])}.tar.gz")
    big = :binary.copy("x", QPBX.Core.max_upload(:audio) + 1)

    :ok =
      :erl_tar.create(
        String.to_charlist(path),
        [{~c"a.json", "{}"}, {~c"files/recordings/long.wav", big}],
        [:compressed]
      )

    {:ok, entries} = Archive.entries(path)
    assert {:ok, files} = Archive.read(path, Enum.filter(entries, &Archive.fits?/1))
    assert Map.keys(files) == ["a.json"]
    File.rm(path)
  end
end
