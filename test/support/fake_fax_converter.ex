defmodule QPBX.Fax.FakeConverter do
  @moduledoc "Tests: a \"PDF\" made from the TIFF's bytes, or an error for a file named bad.tif."
  @behaviour QPBX.Fax.Converter

  @impl true
  def tiff_to_pdf(path) do
    if Path.basename(path) == "bad.tif",
      do: {:error, :broken},
      else: {:ok, "%PDF-1.4 fake of " <> File.read!(path)}
  end
end
