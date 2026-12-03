defmodule QPBX.Fax.Converter do
  @moduledoc """
  Turns a received fax (TIFF) into a PDF. The adapter is set with `config :qpbx, QPBX.Fax,
  converter: ...`; production uses `QPBX.Fax.Converter.Tiff2Pdf`, tests a fake.
  """
  @callback tiff_to_pdf(tiff_path :: String.t()) :: {:ok, binary()} | {:error, term()}

  @doc "A document to send (`:pdf` or `:tiff`) as a fax TIFF: `{:ok, tiff_path, pages}`."
  @callback to_fax_tiff(path :: String.t(), kind :: :pdf | :tiff) ::
              {:ok, String.t(), pos_integer()} | {:error, term()}

  @doc "Images (JPEG, PNG) as one PDF, one page each, upright and portrait: `{:ok, pdf_bytes}`."
  @callback images_to_pdf(paths :: [String.t()]) :: {:ok, binary()} | {:error, term()}

  def tiff_to_pdf(path), do: impl().tiff_to_pdf(path)
  def images_to_pdf(paths), do: impl().images_to_pdf(paths)
  def to_fax_tiff(path, kind), do: impl().to_fax_tiff(path, kind)

  defp impl, do: Application.get_env(:qpbx, QPBX.Fax, [])[:converter] || __MODULE__.Tiff2Pdf
end

defmodule QPBX.Fax.Converter.Tiff2Pdf do
  @moduledoc """
  The real converters, each in its own OS process with limits (`timeout`, `prlimit`: memory,
  file size, no new processes), so a broken or hostile file cannot take the app down. On a
  server each runs in its own AppArmor sandbox (`qpbx-convert`, stacked on the app's profile):
  no network, and of the app's files only the temporary folder it converts in.
  `tiff2pdf` (libtiff-tools) for received faxes; ghostscript (`-dSAFER`) for documents to
  send, at fax resolution (204x196, A4, the page fitted), at most 100 pages, a TIFF first made
  a PDF by `tiff2pdf`; pages counted with `tiffinfo`; images made a PDF by
  `priv/fax/images_to_pdf.py` (Pillow: EXIF orientation, portrait, grey).
  """
  @behaviour QPBX.Fax.Converter

  @seconds 120
  @memory 512 * 1024 * 1024
  @gs_memory 1024 * 1024 * 1024
  @max_file 200 * 1024 * 1024
  @max_pages 100

  @impl true
  # sobelow_skip ["Traversal.FileModule"]
  # The paths are ours (the private temporary folder and a fresh UUID).
  def tiff_to_pdf(tiff) do
    pdf = Path.rootname(tiff) <> ".pdf"

    try do
      case limited(@memory, ["tiff2pdf", "-o", pdf, tiff]) do
        {_, 0} -> File.read(pdf)
        {out, code} -> {:error, {:tiff2pdf, code, String.slice(out, 0, 300)}}
      end
    after
      File.rm(pdf)
    end
  end

  @impl true
  # sobelow_skip ["Traversal.FileModule"]
  # The paths are ours (the private temporary folder and a fresh UUID).
  def to_fax_tiff(path, :tiff) do
    pdf = Path.rootname(path) <> "-in.pdf"

    try do
      case limited(@memory, ["tiff2pdf", "-o", pdf, path]) do
        {_, 0} -> to_fax_tiff(pdf, :pdf)
        {out, code} -> {:error, {:tiff2pdf, code, String.slice(out, 0, 300)}}
      end
    after
      File.rm(pdf)
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  def to_fax_tiff(path, :pdf) do
    tiff = Path.rootname(path) <> "-fax.tif"

    # One page past the most, so a longer document is refused rather than cut short.
    gs =
      ~w(gs -q -dSAFER -dBATCH -dNOPAUSE -sDEVICE=tiffg3 -r204x196 -sPAPERSIZE=a4 -dFIXEDMEDIA
         -dPDFFitPage) ++ ["-dLastPage=#{@max_pages + 1}", "-sOutputFile=#{tiff}", path]

    with {_, 0} <- limited(@gs_memory, gs),
         {info, 0} <- limited(@memory, ["tiffinfo", tiff]),
         pages when pages in 1..@max_pages <- length(Regex.scan(~r/TIFF Directory/, info)) do
      {:ok, tiff, pages}
    else
      {out, code} when is_binary(out) ->
        File.rm(tiff)
        {:error, {:ghostscript, code, String.slice(out, 0, 300)}}

      0 ->
        File.rm(tiff)
        {:error, :no_pages}

      _ ->
        File.rm(tiff)
        {:error, :too_many_pages}
    end
  end

  @impl true
  # sobelow_skip ["Traversal.FileModule"]
  def images_to_pdf(paths) do
    pdf = Path.join(Path.dirname(hd(paths)), "images-#{System.unique_integer([:positive])}.pdf")
    script = Application.app_dir(:qpbx, "priv/fax/images_to_pdf.py")

    try do
      case limited(@memory, ["python3", "-I", script, pdf | paths]) do
        {_, 0} -> File.read(pdf)
        {out, code} -> {:error, {:images_to_pdf, code, String.slice(out, 0, 300)}}
      end
    after
      File.rm(pdf)
    end
  end

  # The arguments are a list, never a shell line. Temporary files go to the folder the files
  # are in (the sandbox writes nowhere else); --nproc=1: the app's user already has more
  # processes than that, so the converter cannot start any.
  # sobelow_skip ["CI.System"]
  defp limited(memory, argv) do
    limits = ["--as=#{memory}", "--fsize=#{@max_file}", "--nproc=1", "--"]

    System.cmd("timeout", ["#{@seconds}", "prlimit" | limits] ++ argv,
      stderr_to_stdout: true,
      env: [{"TMPDIR", QPBX.Storage.temp_dir()}]
    )
  end
end
