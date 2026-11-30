defmodule QPBX.Fax.Converter do
  @moduledoc """
  Turns a received fax (TIFF) into a PDF. The adapter is set with `config :qpbx, QPBX.Fax,
  converter: ...`; production uses `QPBX.Fax.Converter.Tiff2Pdf`, tests a fake.
  """
  @callback tiff_to_pdf(tiff_path :: String.t()) :: {:ok, binary()} | {:error, term()}

  def tiff_to_pdf(path), do: impl().tiff_to_pdf(path)

  defp impl, do: Application.get_env(:qpbx, QPBX.Fax, [])[:converter] || __MODULE__.Tiff2Pdf
end

defmodule QPBX.Fax.Converter.Tiff2Pdf do
  @moduledoc """
  `tiff2pdf` (libtiff-tools) in its own OS process with limits: 120 seconds (`timeout`) and
  512 MB of memory (`prlimit`), so a broken or hostile file cannot take the app down.
  """
  @behaviour QPBX.Fax.Converter

  @seconds 120
  @memory 512 * 1024 * 1024

  @impl true
  # sobelow_skip ["Traversal.FileModule", "CI.System"]
  # The paths are ours (the private temporary folder and a fresh UUID); the arguments are a list,
  # never a shell line.
  def tiff_to_pdf(tiff) do
    pdf = Path.rootname(tiff) <> ".pdf"

    args = ["#{@seconds}", "prlimit", "--as=#{@memory}", "--", "tiff2pdf", "-o", pdf, tiff]

    try do
      case System.cmd("timeout", args, stderr_to_stdout: true) do
        {_, 0} -> File.read(pdf)
        {out, code} -> {:error, {:tiff2pdf, code, String.slice(out, 0, 300)}}
      end
    after
      File.rm(pdf)
    end
  end
end
