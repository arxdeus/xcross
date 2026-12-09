#!/usr/bin/env python3
# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only
"""Builds text_fonts.pdf: one page exercising the PDF font machinery with
embedded subsets of Fira Code (SIL OFL 1.1, renamed "XTSans" as the OFL
requires for modified versions).

  F1  simple TrueType, MacRomanEncoding + Differences, Widths
  F2  Type0 / CIDFontType2, Identity-H, CIDToGIDMap stream, W array
  F3  Type0 / CIDFontType0 (CFF OpenType), Identity-V (vertical), W2

usage: make_text_fonts.py FiraCode-Regular.ttf  (needs fontTools)
The reference text_fonts_ref.png is `sips -s format png -Z 256`.
"""

import io
import sys
import zlib

from fontTools import subset
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.t2CharStringPen import T2CharStringPen
from fontTools.ttLib import TTFont

TEXT = "Abgé AWy xyz"


def renamed(font):
    for rec in font["name"].names:
        if rec.nameID in (1, 3, 4, 6, 16, 17):
            rec.string = "XTSans"
    return font


def subset_ttf(path):
    opts = subset.Options()
    opts.glyph_names = True
    opts.notdef_outline = True
    opts.name_IDs = ["*"]
    f = TTFont(path)
    s = subset.Subsetter(opts)
    s.populate(text=TEXT)
    s.subset(f)
    return renamed(f)


def to_cff(tt):
    order = tt.getGlyphOrder()
    gs = tt.getGlyphSet()
    charstrings = {}
    for g in order:
        pen = T2CharStringPen(tt["hmtx"][g][0], gs)
        gs[g].draw(pen)
        charstrings[g] = pen.getCharString()
    fb = FontBuilder(tt["head"].unitsPerEm, isTTF=False)
    fb.setupGlyphOrder(order)
    fb.setupCharacterMap(tt.getBestCmap())
    fb.setupCFF("XTSans", {"FullName": "XTSans"}, charstrings, {})
    fb.setupHorizontalMetrics({g: tt["hmtx"][g] for g in order})
    fb.setupHorizontalHeader(ascent=tt["hhea"].ascent, descent=tt["hhea"].descent)
    fb.setupNameTable({"familyName": "XTSans", "styleName": "Regular"})
    fb.setupOS2()
    fb.setupPost()
    out = io.BytesIO()
    fb.font.save(out)
    return out.getvalue()


def main():
    tt = subset_ttf(sys.argv[1])
    buf = io.BytesIO()
    tt.save(buf)
    ttf = buf.getvalue()
    otf = to_cff(tt)
    cmap = tt.getBestCmap()
    order = tt.getGlyphOrder()
    upem = tt["head"].unitsPerEm
    gid = {c: order.index(cmap[ord(c)]) for c in set(TEXT)}
    adv = {c: tt["hmtx"][cmap[ord(c)]][0] * 1000 // upem for c in set(TEXT)}

    # F1: MacRoman, with Differences remapping code 1 to /b (so "A\x01g"
    # shows "Abg") and 0x8E = eacute.
    f1_codes = {"A": 0x41, "b": 1, "g": 0x67, "é": 0x8E}
    widths = [0] * 256
    for ch, code in f1_codes.items():
        widths[code] = adv[ch]
    f1_text = bytes([0x41, 1, 0x67, 0x8E])

    # F2: CIDs 1.. in TEXT order, mapped to GIDs through CIDToGIDMap.
    f2_chars = "AWy"
    cid_to_gid = bytearray(2 * (len(f2_chars) + 1))
    for i, ch in enumerate(f2_chars):
        cid_to_gid[2 * (i + 1)] = gid[ch] >> 8
        cid_to_gid[2 * (i + 1) + 1] = gid[ch] & 0xFF
    f2_text = b"".join((i + 1).to_bytes(2, "big") for i in range(len(f2_chars)))
    f2_w = " ".join(str(adv[c]) for c in f2_chars)

    # F3: CFF OpenType: CID = GID; vertical.
    f3_chars = "xyz"
    f3_text = b"".join(gid[c].to_bytes(2, "big") for c in f3_chars)

    content = (
        b"BT /F1 14 Tf 0.75 0 0.2 rg 4 30 Td <" + f1_text.hex().encode() + b"> Tj ET\n"
        b"BT /F2 14 Tf 0 0.2 0.5 rg 2 Tr 0.5 w 0.6 0.8 1 RG 4 10 Td 1 Tc <"
        + f2_text.hex().encode()
        + b"> Tj ET\n"
        b"BT /F3 10 Tf 0 0.5 0 rg 52 42 Td <" + f3_text.hex().encode() + b"> Tj ET\n"
    )

    objs = []

    def add(body):
        objs.append(body)
        return len(objs)

    def stream(data, extra=b""):
        z = zlib.compress(data, 9)
        return (
            b"<< /Length %d /Filter /FlateDecode %s >>\nstream\n" % (len(z), extra)
            + z
            + b"\nendstream"
        )

    catalog = add(b"<< /Type /Catalog /Pages 2 0 R >>")
    pages = add(b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>")
    page = add(b"")
    contents = add(stream(content))
    ff2 = add(stream(ttf, b"/Length1 %d" % len(ttf)))
    ff3 = add(stream(otf, b"/Subtype /OpenType"))
    bbox = b"[-100 -300 1100 1000]"
    desc_tt = add(
        b"<< /Type /FontDescriptor /FontName /XTSans /Flags 32 /FontBBox %s "
        b"/ItalicAngle 0 /Ascent 935 /Descent -265 /CapHeight 689 /StemV 80 "
        b"/FontFile2 %d 0 R >>" % (bbox, ff2)
    )
    desc_cff = add(
        b"<< /Type /FontDescriptor /FontName /XTSans /Flags 32 /FontBBox %s "
        b"/ItalicAngle 0 /Ascent 935 /Descent -265 /CapHeight 689 /StemV 80 "
        b"/FontFile3 %d 0 R >>" % (bbox, ff3)
    )
    f1 = add(
        b"<< /Type /Font /Subtype /TrueType /BaseFont /XTSans /FirstChar 0 "
        b"/LastChar 255 /Widths [%s] /FontDescriptor %d 0 R /Encoding "
        b"<< /Type /Encoding /BaseEncoding /MacRomanEncoding "
        b"/Differences [1 /b] >> >>"
        % (" ".join(map(str, widths)).encode(), desc_tt)
    )
    c2g = add(stream(bytes(cid_to_gid)))
    cid2 = add(
        b"<< /Type /Font /Subtype /CIDFontType2 /BaseFont /XTSans "
        b"/CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> "
        b"/FontDescriptor %d 0 R /DW 1000 /W [1 [%s]] /CIDToGIDMap %d 0 R >>"
        % (desc_tt, f2_w.encode(), c2g)
    )
    f2 = add(
        b"<< /Type /Font /Subtype /Type0 /BaseFont /XTSans /Encoding /Identity-H "
        b"/DescendantFonts [%d 0 R] >>" % cid2
    )
    cid3 = add(
        b"<< /Type /Font /Subtype /CIDFontType0 /BaseFont /XTSans "
        b"/CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> "
        b"/FontDescriptor %d 0 R /DW 600 /DW2 [880 -1100] >>" % desc_cff
    )
    f3 = add(
        b"<< /Type /Font /Subtype /Type0 /BaseFont /XTSans /Encoding /Identity-V "
        b"/DescendantFonts [%d 0 R] >>" % cid3
    )
    objs[page - 1] = (
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 64 48] /Contents %d 0 R "
        b"/Resources << /Font << /F1 %d 0 R /F2 %d 0 R /F3 %d 0 R >> >> >>"
        % (contents, f1, f2, f3)
    )
    out = bytearray(b"%PDF-1.4\n")
    offsets = []
    for i, body in enumerate(objs):
        offsets.append(len(out))
        out += b"%d 0 obj\n" % (i + 1) + body + b"\nendobj\n"
    xref = len(out)
    out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1)
    for o in offsets:
        out += b"%010d 00000 n \n" % o
    out += (
        b"trailer\n<< /Size %d /Root %d 0 R >>\nstartxref\n%d\n%%%%EOF\n"
        % (len(objs) + 1, catalog, xref)
    )
    sys.stdout.buffer.write(out)


main()
