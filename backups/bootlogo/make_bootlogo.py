"""Make the K2 Plus boot logo (vendor U-Boot, boot-resource partition: bootlogo.bmp).

Format the bootloader expects (read from the stock file, bootlogo_stock.bmp):
  BMP, 40-byte header, 480 x 800, 24 bit, uncompressed, 1152054 bytes.
The panel is mounted sideways (the kernel console uses fbcon=rotate:1), so the picture is drawn
upright at 800 x 480 and turned 90 degrees clockwise into the 480 x 800 file.

  py -3 make_bootlogo.py <logo.pdf|png> [out.bmp]
"""
import struct
import sys

from PIL import Image

W, H = 800, 480          # what the viewer sees (landscape)
FILL = 0.86              # logo width as a fraction of the screen width


def load(path):
    if path.lower().endswith('.pdf'):
        import fitz
        page = fitz.open(path)[0]
        pix = page.get_pixmap(matrix=fitz.Matrix(3, 3), alpha=False)
        return Image.frombytes('RGB', (pix.width, pix.height), pix.samples)
    return Image.open(path).convert('RGB')


def logo_box(img):
    # Drop the thin page frame, then the tight box around everything that is not near-black.
    w, h = img.size
    m = max(4, int(min(w, h) * 0.01))
    img = img.crop((m, m, w - m, h - m))
    mask = img.convert('L').point(lambda v: 255 if v > 40 else 0)
    box = mask.getbbox()
    if box is None:
        raise SystemExit('no logo found (image is all dark)')
    return img.crop(box)


def main():
    src = sys.argv[1]
    out = sys.argv[2] if len(sys.argv) > 2 else 'bootlogo.bmp'
    logo = logo_box(load(src))
    scale = min(W * FILL / logo.width, H * 0.80 / logo.height)
    logo = logo.resize((round(logo.width * scale), round(logo.height * scale)), Image.LANCZOS)
    canvas = Image.new('RGB', (W, H), (0, 0, 0))
    canvas.paste(logo, ((W - logo.width) // 2, (H - logo.height) // 2))
    canvas.save(out.rsplit('.', 1)[0] + '_upright.png')
    panel = canvas.transpose(Image.Transpose.ROTATE_270)     # 90 degrees clockwise -> 480 x 800
    panel.save(out, format='BMP')
    b = open(out, 'rb').read()
    hs, w, h, _, bpp, comp = struct.unpack_from('<IiiHHI', b, 14)
    assert (b[:2], len(b), struct.unpack_from('<I', b, 10)[0], hs, w, h, bpp, comp) == \
        (b'BM', 1152054, 54, 40, 480, 800, 24, 0), 'BMP does not match the stock format'
    print('%s: 480x800 24-bit BMP, %d bytes, logo %dx%d on %dx%d' % (out, len(b), logo.width,
                                                                     logo.height, W, H))


if __name__ == '__main__':
    main()
