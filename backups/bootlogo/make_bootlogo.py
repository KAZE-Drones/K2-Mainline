"""Make the K2 Plus boot logo (vendor U-Boot, boot-resource partition: bootlogo.bmp).

Format the bootloader expects (read from the stock file, bootlogo_stock.bmp):
  BMP, 40-byte header, 480 x 800, 24 bit, uncompressed, 1152054 bytes.
The panel is mounted sideways (the kernel console uses fbcon=rotate:1), so the picture is drawn
upright at 800 x 480 and turned 90 degrees clockwise into the 480 x 800 file.

  python3 make_bootlogo.py <logo.pdf|png> [out.bmp]
      a logo on a black screen: the picture is cropped to the logo, scaled and centred
  python3 make_bootlogo.py <picture.png> [out.bmp] --full [--bg RRGGBB]
      a finished full-screen picture, best drawn at 800 x 480: scaled to fit the screen, and any
      space left over is filled with --bg (default: the picture's top-left pixel)

Also writes <out>_upright.png, the picture as it will look on the screen. Needs Pillow
(sudo apt install python3-pil); a PDF also needs PyMuPDF. Put the result on the printer with
install_bootlogo.sh.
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
    args = sys.argv[1:]
    full = '--full' in args
    bg = None
    if '--bg' in args:
        v = args[args.index('--bg') + 1].lstrip('#')
        bg = tuple(int(v[i:i + 2], 16) for i in (0, 2, 4))
        del args[args.index('--bg'):args.index('--bg') + 2]
    args = [a for a in args if a != '--full']
    if not args:
        raise SystemExit(__doc__)
    src = args[0]
    out = args[1] if len(args) > 1 else 'bootlogo.bmp'
    if full:
        logo = load(src)
        scale = min(W / logo.width, H / logo.height)
        canvas = Image.new('RGB', (W, H), bg or logo.getpixel((0, 0)))
    else:
        logo = logo_box(load(src))
        scale = min(W * FILL / logo.width, H * 0.80 / logo.height)
        canvas = Image.new('RGB', (W, H), bg or (0, 0, 0))
    logo = logo.resize((round(logo.width * scale), round(logo.height * scale)), Image.LANCZOS)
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
