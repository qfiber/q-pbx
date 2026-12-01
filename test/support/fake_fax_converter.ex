defmodule QPBX.Fax.FakeConverter do
  @moduledoc "Tests: a \"PDF\" made from the TIFF's bytes, or an error for a file named bad.tif."
  @behaviour QPBX.Fax.Converter

  @impl true
  def tiff_to_pdf(path) do
    if Path.basename(path) == "bad.tif",
      do: {:error, :broken},
      else: {:ok, "%PDF-1.4 fake of " <> File.read!(path)}
  end

  # The "TIFF" is the document's bytes; its pages are the number of "page" words in it (1 at least).
  @impl true
  def to_fax_tiff(path, _kind) do
    doc = File.read!(path)
    tiff = Path.rootname(path) <> "-fax.tif"
    File.write!(tiff, doc)
    {:ok, tiff, max(length(Regex.scan(~r/page/, doc)), 1)}
  end
end
