defmodule QPBX.Telephony.Recordings.Mp3Test do
  use ExUnit.Case, async: true
  alias QPBX.Telephony.Recordings.Mp3

  # MPEG 2 layer 3, 32 kbit/s, 16 kHz, mono (as FreeSWITCH records): 144 bytes, 36 ms.
  defp frame(byte, text \\ ""),
    do: <<0xFF, 0xF3, 0x48, 0xC4>> <> text <> :binary.copy(<<byte>>, 140 - byte_size(text))

  defp audio(byte, count), do: :binary.copy(frame(byte), count)
  defp info, do: frame(0, "...Info")

  test "tags and the frame count are left out, the audio is not" do
    id3 = <<"ID3", 4, 0, 0, 0, 0, 1, 2>> <> :binary.copy("t", 130)
    id3v1 = "TAG" <> :binary.copy(" ", 125)
    assert Mp3.frames(id3 <> info() <> audio(1, 10) <> id3v1) == audio(1, 10)
    assert Mp3.frames(audio(1, 10)) == audio(1, 10)
    assert Mp3.frames("not mp3") == "not mp3"
  end

  test "how long it plays" do
    assert Mp3.seconds(info() <> audio(1, 1000)) == 36
    assert Mp3.seconds(String.duplicate("x", 4096)) == nil
    assert Mp3.seconds("") == nil
  end

  @tag :tmp_dir
  test "what was heard first is put in front, its files removed", %{tmp_dir: dir} do
    [a, b, call] = for n <- ~w(a b call), do: Path.join(dir, n)
    File.write!(a, info() <> audio(1, 2))
    File.write!(b, info() <> audio(2, 2))
    File.write!(call, info() <> audio(3, 2))
    assert Mp3.prepend(call, []) == :ok
    assert File.read!(call) == info() <> audio(3, 2)
    assert Mp3.prepend(call, [a, b]) == :ok
    assert File.read!(call) == audio(1, 2) <> audio(2, 2) <> audio(3, 2)
    refute File.exists?(a) or File.exists?(b)
    assert {:error, :enoent} = Mp3.prepend(call, [a])
    assert File.read!(call) == audio(1, 2) <> audio(2, 2) <> audio(3, 2)
  end
end
