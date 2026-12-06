"""Crée des PDF de test variés pour comparer deux versions de Ghostscript.

Usage : python3 engine/tests/make_corpus.py dossier-de-sortie

Chaque PDF contient une grande image non compressée : la compression le réduit donc toujours
nettement et le remplace, ce qui permet de comparer les résultats. Les pages exercent aussi
les ressources de Ghostscript : polices standard non incorporées (Resource/Font), texte
japonais sans police incorporée (CMap et police de substitution CIDFSubst), police
TrueType absente, niveaux de gris, noir et blanc, plusieurs pages.
"""

import math
import sys
import zlib
from pathlib import Path


def image_bytes(w, h, channels, seed):
    """Image déterministe aux dégradés irréguliers (difficile à compresser sans perte)."""
    out = bytearray()
    state = seed
    for y in range(h):
        for x in range(w):
            for c in range(channels):
                state = (state * 1103515245 + 12345) & 0x7FFFFFFF
                v = 128 + 100 * math.sin(x * (0.031 + 0.007 * c) + y * 0.017 * (c + 1)) + (state >> 16) % 24
                out.append(max(0, min(255, int(v))))
    return bytes(out)


def mono_bytes(w, h):
    row = (w + 7) // 8
    out = bytearray()
    for y in range(h):
        for bx in range(row):
            out.append(0xFF if ((y // 8) + bx) % 2 else (0x0F if y % 3 else 0xF0))
    return bytes(out)


class Pdf:
    def __init__(self):
        self.objects = []

    def add(self, body):
        self.objects.append(body if isinstance(body, bytes) else body.encode("latin-1"))
        return len(self.objects)

    def stream(self, dictionary, data, compress=False):
        if compress:
            data = zlib.compress(data)
            dictionary += " /Filter /FlateDecode"
        return self.add(f"<< {dictionary} /Length {len(data)} >>\nstream\n".encode() + data + b"\nendstream")

    def save(self, path, pages, info=""):
        kids_id = len(self.objects) + 1
        page_ids = []
        objs = []
        for content_id, resources in pages:
            objs.append(
                f"<< /Type /Page /Parent {kids_id} 0 R /MediaBox [0 0 612 792] "
                f"/Resources {resources} /Contents {content_id} 0 R >>"
            )
        pages_id = self.add("")  # réservé : /Pages
        for o in objs:
            page_ids.append(self.add(o))
        self.objects[pages_id - 1] = (
            f"<< /Type /Pages /Kids [{' '.join(f'{i} 0 R' for i in page_ids)}] /Count {len(page_ids)} >>"
        ).encode()
        catalog = self.add(f"<< /Type /Catalog /Pages {pages_id} 0 R >>")
        info_id = self.add(f"<< /Title (Corpus PDF Compress) /Producer (make_corpus.py) {info} >>")
        out = bytearray(b"%PDF-1.7\n%\xe2\xe3\xcf\xd3\n")
        offsets = []
        for i, body in enumerate(self.objects, 1):
            offsets.append(len(out))
            out += f"{i} 0 obj\n".encode() + body + b"\nendobj\n"
        xref = len(out)
        out += f"xref\n0 {len(self.objects) + 1}\n0000000000 65535 f \n".encode()
        for off in offsets:
            out += f"{off:010d} 00000 n \n".encode()
        out += (
            f"trailer\n<< /Size {len(self.objects) + 1} /Root {catalog} 0 R /Info {info_id} 0 R "
            f"/ID [<00112233445566778899aabbccddeeff> <00112233445566778899aabbccddeeff>] >>\n"
            f"startxref\n{xref}\n%%EOF\n"
        ).encode()
        Path(path).write_bytes(out)


def rgb_image(pdf, w=700, h=700, seed=1):
    return pdf.stream(
        f"/Type /XObject /Subtype /Image /Width {w} /Height {h} /ColorSpace /DeviceRGB /BitsPerComponent 8",
        image_bytes(w, h, 3, seed),
    )


def simple_font(pdf, name, subtype="Type1"):
    return pdf.add(f"<< /Type /Font /Subtype /{subtype} /BaseFont /{name} /Encoding /WinAnsiEncoding >>")


def text_page(pdf, fonts, lines, image_id, extra=""):
    ops = ["q 400 0 0 400 106 80 cm /Im0 Do Q", "BT"]
    y = 740
    for font, size, text in lines:
        ops.append(f"/{font} {size} Tf 1 0 0 1 60 {y} Tm {text} Tj")
        y -= size + 10
    ops.append("ET")
    content = pdf.stream("", "\n".join(ops).encode("latin-1"))
    font_dict = " ".join(f"/{k} {v} 0 R" for k, v in fonts.items())
    return content, f"<< /Font << {font_dict} >> /XObject << /Im0 {image_id} 0 R {extra}>> >>"


def standard_fonts(path):
    pdf = Pdf()
    img = rgb_image(pdf, seed=2)
    names = ["Helvetica", "Helvetica-Bold", "Times-Roman", "Times-Italic", "Courier", "Symbol", "ZapfDingbats"]
    fonts = {f"F{i}": simple_font(pdf, n) for i, n in enumerate(names)}
    lines = [(f"F{i}", 18, f"(Police {n} : \xe9t\xe9, \xe0 bient\xf4t, \x80 12,50)") for i, n in enumerate(names)]
    pdf.save(path, [text_page(pdf, fonts, lines, img)])


def missing_truetype(path):
    pdf = Pdf()
    img = rgb_image(pdf, seed=3)
    fonts = {
        "F0": simple_font(pdf, "Arial,Bold", "TrueType"),
        "F1": simple_font(pdf, "Calibri", "TrueType"),
        "F2": simple_font(pdf, "PoliceInexistante-Regular", "TrueType"),
    }
    lines = [("F0", 20, "(Arial gras absent)"), ("F1", 20, "(Calibri absent)"), ("F2", 20, "(Police inconnue)")]
    pdf.save(path, [text_page(pdf, fonts, lines, img)])


def japanese(path):
    pdf = Pdf()
    img = rgb_image(pdf, seed=4)
    descriptor = pdf.add(
        "<< /Type /FontDescriptor /FontName /KozMinPr6N-Regular /Flags 6 /FontBBox [-437 -340 1147 1317] "
        "/ItalicAngle 0 /Ascent 880 /Descent -120 /CapHeight 742 /StemV 80 >>"
    )
    cid = pdf.add(
        "<< /Type /Font /Subtype /CIDFontType0 /BaseFont /KozMinPr6N-Regular "
        "/CIDSystemInfo << /Registry (Adobe) /Ordering (Japan1) /Supplement 6 >> "
        f"/FontDescriptor {descriptor} 0 R /DW 1000 >>"
    )
    font = pdf.add(
        "<< /Type /Font /Subtype /Type0 /BaseFont /KozMinPr6N-Regular-UniJIS-UCS2-H "
        f"/Encoding /UniJIS-UCS2-H /DescendantFonts [{cid} 0 R] >>"
    )
    text = "<" + "".join(f"{ord(c):04X}" for c in "日本語の文書を圧縮します。") + ">"
    content, res = text_page(pdf, {"F0": font}, [("F0", 24, text)], img)
    pdf.save(path, [(content, res)])


def gray_and_mono(path):
    pdf = Pdf()
    w, h = 900, 900
    gray = pdf.stream(
        f"/Type /XObject /Subtype /Image /Width {w} /Height {h} /ColorSpace /DeviceGray /BitsPerComponent 8",
        image_bytes(w, h, 1, 5),
    )
    mono = pdf.stream(
        f"/Type /XObject /Subtype /Image /Width 2400 /Height 2400 /ColorSpace /DeviceGray /BitsPerComponent 1",
        mono_bytes(2400, 2400),
    )
    content = pdf.stream("", b"q 300 0 0 300 50 450 cm /G Do Q q 300 0 0 300 260 60 cm /M Do Q")
    pdf.save(path, [(content, f"<< /XObject << /G {gray} 0 R /M {mono} 0 R >> >>")])


def multi_page(path):
    pdf = Pdf()
    font = simple_font(pdf, "Helvetica")
    pages = []
    for n in range(1, 4):
        img = rgb_image(pdf, 500, 500, seed=10 + n)
        pages.append(text_page(pdf, {"F0": font}, [("F0", 28, f"(Page {n} sur 3)")], img))
    pdf.save(path, pages, info="/Author (Test) /Subject (Plusieurs pages)")


def main():
    out = Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    standard_fonts(out / "polices-standard.pdf")
    missing_truetype(out / "truetype-absente.pdf")
    japanese(out / "japonais.pdf")
    gray_and_mono(out / "gris-et-noir-blanc.pdf")
    multi_page(out / "plusieurs pages é.pdf")


if __name__ == "__main__":
    main()
