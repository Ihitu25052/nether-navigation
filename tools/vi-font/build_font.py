"""Add Vietnamese letters U+1EA0..U+1EF9 (Inter Medium 32 px, 2 bpp) to the watch's sans32.font."""
import sys, struct, unicodedata
sys.path.insert(0, __import__('os').path.dirname(__file__))
import lvf, freetype
src, dst, ttf = sys.argv[1], sys.argv[2], sys.argv[3]
d = open(src, 'rb').read(); t = lvf.tables(d); h = lvf.head(d, 0)
subs = lvf.cmap(d, t['cmap'][0]); cm = lvf.charmap(d, t['cmap'][0], subs); loc = lvf.loca(d, t)
FIRST, LAST = 0x1EA0, 0x1EF9
assert not any(FIRST <= c <= LAST for c in cm)
face = freetype.Face(ttf); face.set_pixel_sizes(0, h['font_size'])
gid0 = len(loc); new = []
for cp in range(FIRST, LAST + 1):
    ch = chr(cp); face.load_char(ch)
    gl = face.glyph; b = gl.bitmap
    px = [b.buffer[r * b.pitch + c] >> 6 for r in range(b.rows) for c in range(b.width)]
    base = unicodedata.normalize('NFD', ch)
    # advance: the stock base letter's (a, â, ơ ...) so spacing matches the rest of the text
    bch = unicodedata.normalize('NFC', base[0] + ''.join(m for m in base[1:] if m in '\u0302\u0306\u031b'))
    adv = lvf.glyph(d, t, h, loc, cm[ord(bch)])['adv'] if ord(bch) in cm else round(gl.linearHoriAdvance / 65536 * 16)
    g = dict(adv=adv, x=gl.bitmap_left, y=gl.bitmap_top - b.rows, w=b.width, h=b.rows, px=px)
    rec = lvf.encode_glyph(h, g)
    stride = (g['w'] * h['bpp'] + 7) // 8
    assert len(rec) - 5 <= stride * g['h'], (ch, len(rec), stride * g['h'])   # firmware reads stride*h bytes
    assert -64 <= g['x'] < 64 and -64 <= g['y'] < 64 and g['w'] < 128 and g['h'] < 128
    assert lvf.glyph(rec, {'glyf': (0, 0)}, h, [0], 0)['px'] == px
    new.append(rec)
# cmap: one more format-2 (sequential) subtable, kept in code order
cp_, csz = t['cmap']; nsub = len(subs)
hdrs = d[cp_ + 12: cp_ + 12 + 16 * nsub]; data = d[cp_ + 12 + 16 * nsub: cp_ + csz]
out_h = []
inserted = False
for i, s in enumerate(subs):
    if not inserted and s['start'] > LAST:
        out_h.append(('new', None)); inserted = True
    out_h.append(('old', i))
blob = b''
for kind, i in out_h:
    if kind == 'new':
        blob += struct.pack('<IIHHHBx', 12 + 16 * (nsub + 1), FIRST, LAST - FIRST + 1, gid0, LAST - FIRST + 1, 2)
    else:
        hb = bytearray(hdrs[16 * i: 16 * i + 16]); off, = struct.unpack_from('<I', hb, 0)
        struct.pack_into('<I', hb, 0, off + 16); blob += bytes(hb)
cmap_body = struct.pack('<I', nsub + 1) + blob + data
cmap = struct.pack('<I4s', 8 + len(cmap_body), b'cmap') + cmap_body
assert len(cmap) % 4 == 0
# glyf: old records verbatim + new ones; loca grows
gp, gsz = t['glyf']; old_glyf = d[gp + 8: gp + gsz]
offs = list(loc); body = bytearray(old_glyf); end = 8 + len(old_glyf)
for rec in new:
    offs.append(end); body += rec; end += len(rec)
body += b'\0' * (-(8 + len(body)) % 4)
glyf = struct.pack('<I4s', 8 + len(body), b'glyf') + bytes(body)
loca = struct.pack('<I4sI', 12 + 4 * len(offs), b'loca', len(offs)) + struct.pack('<%dI' % len(offs), *offs)
kp, ksz = t['kern']
outb = d[:48] + cmap + loca + glyf + d[kp: kp + ksz]
open(dst, 'wb').write(outb)
print('glyphs', len(loc), '->', len(offs), 'size', len(d), '->', len(outb))
