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

  test "a small archive of a great many empty entries is refused, not listed into memory" do
    path = Path.join(System.tmp_dir!(), "many-#{System.unique_integer([:positive])}.tar.gz")
    # A tar of 100,000 empty files (a 512-byte header each, then the end), listed with 8 MB.
    header = fn n ->
      name = String.pad_trailing("f#{n}", 100, <<0>>)

      fields =
        name <> "0000644\0" <> "0000000\0" <> "0000000\0" <> "00000000000\0" <> "00000000000\0"

      head = fields <> "        " <> "0" <> :binary.copy(<<0>>, 100) <> "ustar\0" <> "00"
      head = String.pad_trailing(head, 512, <<0>>)
      sum = head |> :binary.bin_to_list() |> Enum.sum()
      checksum = :io_lib.format(~c"~6.8.0b", [sum]) |> to_string()
      <<pre::binary-size(148), _::binary-size(8), rest::binary>> = head
      pre <> checksum <> <<0, 32>> <> rest
    end

    tar = [Enum.map(1..100_000, header), :binary.copy(<<0>>, 1024)]
    File.write!(path, :zlib.gzip(tar))

    assert {:error, {:too_large, "backup"}} = Archive.entries(path, 8)
    assert {:ok, list} = Archive.entries(path)
    assert length(list) == 100_000
    File.rm(path)
  end
end
