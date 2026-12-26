defmodule QPBX.Telephony.Recordings.Mp3 do
  @moduledoc """
  Joins MP3 files FreeSWITCH wrote with the same settings (constant bit rate, one rate for all
  recordings): their audio frames one after the other. Each file's tags and its first frame with the
  number of frames ("Info") are left out: a player would take the first file's length for the whole.
  """
  import Bitwise

  @doc "Puts the audio of `before` (files, in order; removed) in front of the file `path`."
  @spec prepend(Path.t(), [Path.t()]) :: :ok | {:error, term()}
  def prepend(_path, []), do: :ok

  # sobelow_skip ["Traversal.FileModule"]
  # The paths are ours: the temporary folder and fresh UUIDs (`QPBX.Telephony.Call.Recorder`).
  def prepend(path, before) do
    audio = for file <- before ++ [path], do: file |> File.read!() |> frames()
    # FreeSWITCH's file is not ours to write in, only to replace.
    joined = path <> ".joined"

    with :ok <- File.write(joined, audio), :ok <- File.rename(joined, path) do
      Enum.each(before, &File.rm/1)
    end
  rescue
    e in File.Error -> {:error, e.reason}
  end

  @doc "The audio frames alone."
  @spec frames(binary()) :: binary()
  def frames(<<"ID3", _::24, a, b, c, d, rest::binary>>) do
    size = (a <<< 21) + (b <<< 14) + (c <<< 7) + d
    if byte_size(rest) >= size, do: rest |> binary_slice(size..-1//1) |> frames(), else: rest
  end

  def frames(audio) do
    audio = without_trailer(audio)

    with {size, _bit_rate} <- header(audio),
         true <- byte_size(audio) >= size,
         <<first::binary-size(^size), rest::binary>> <- audio,
         {_, _} <- :binary.match(first, ["Info", "Xing"]) do
      rest
    else
      _ -> audio
    end
  end

  @doc "How long it plays (constant bit rate); nil when it is not MP3."
  @spec seconds(binary()) :: non_neg_integer() | nil
  def seconds(audio) do
    audio = frames(audio)
    with {_size, bit_rate} <- header(audio), do: div(byte_size(audio) * 8, bit_rate)
  end

  # ID3v1: the last 128 bytes.
  defp without_trailer(audio) do
    at = byte_size(audio) - 128

    if at >= 0 and binary_slice(audio, at, 3) == "TAG",
      do: binary_slice(audio, 0, at),
      else: audio
  end

  @mpeg1 {0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320}
  @mpeg2 {0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160}
  @rates {44_100, 48_000, 32_000}

  # A layer 3 frame's length and bit rate from its header (version 3: MPEG 1, 2: MPEG 2, 0: MPEG 2.5).
  defp header(<<0x7FF::11, version::2, 1::2, _::1, bits::4, rate::2, pad::1, _::9, _::binary>>)
       when version != 1 and bits in 1..14 and rate < 3 do
    {table, samples, divide} =
      case version do
        3 -> {@mpeg1, 144, 1}
        2 -> {@mpeg2, 72, 2}
        0 -> {@mpeg2, 72, 4}
      end

    bit_rate = elem(table, bits) * 1000
    {div(samples * bit_rate, div(elem(@rates, rate), divide)) + pad, bit_rate}
  end

  defp header(_), do: nil
end
