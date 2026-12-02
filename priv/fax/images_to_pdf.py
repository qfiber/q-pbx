"""Images (JPEG, PNG) to one PDF for sending as a fax, one page per image.

Run by QPBX.Fax.Converter in its own limited process: images_to_pdf.py OUT.pdf IMAGE...
Each image is turned upright (its EXIF orientation), turned a quarter if it is wider than tall
(fax pages are portrait), made grey (Ghostscript dithers it to black and white at fax
resolution) and sized to fit an A4 page.
"""
import sys

from PIL import Image, ImageOps

# Refuse decompression bombs (a small file that unpacks to a huge picture): 50 megapixels.
Image.MAX_IMAGE_PIXELS = 50_000_000
A4 = (8.27, 11.69)


def page(path):
    img = Image.open(path)
    if img.format not in ("JPEG", "PNG"):
        raise ValueError(f"{img.format} is not JPEG or PNG")
    img = ImageOps.exif_transpose(img)
    if img.width > img.height:
        img = img.rotate(90, expand=True)
    if img.mode in ("RGBA", "LA", "P"):
        # A transparent background prints white, not black.
        img = img.convert("RGBA")
        white = Image.new("RGBA", img.size, "white")
        img = Image.alpha_composite(white, img)
    return img.convert("L")


def main(out, paths):
    pages = [page(p) for p in paths]
    # The resolution that makes the image exactly fit A4 (Ghostscript then fits the page).
    dpi = max(pages[0].width / A4[0], pages[0].height / A4[1])
    pages[0].save(out, "PDF", resolution=dpi, save_all=True, append_images=pages[1:])


if __name__ == "__main__":
    if len(sys.argv) < 3:
        sys.exit("usage: images_to_pdf.py OUT.pdf IMAGE...")
    try:
        main(sys.argv[1], sys.argv[2:])
    except Exception as e:  # noqa: BLE001 - one line for the app's log, no traceback
        sys.exit(f"images_to_pdf: {e}")
