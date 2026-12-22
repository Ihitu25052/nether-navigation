"""Is the street Google's banner names this street on the map? ("ул. Кольская" ~ "Кольская улица",
"Nguyễn Huệ" ~ "Đường Nguyễn Huệ"). The Swift twin is ios/NavCore/Sources/NavCore/RoadNames.swift.

A name is reduced to its core words: lower case, accents and punctuation dropped, the street kind left out
(улица, проезд, ул., đường, phố, street ...), as Google and OSM write the kind differently or not at all.
"""
from __future__ import annotations

import re
import unicodedata

# street kinds (Russian full and short, Vietnamese, English): not part of the name
KIND_WORDS = frozenset("""
улица ул проезд пр пр-д проспект просп пр-т переулок пер шоссе ш бульвар б-р бул площадь пл набережная наб
тупик туп аллея ал линия мост мкр микрорайон
duong pho ngo ngach hem kiet quoc lo ql tinh tl dai lo
street st road rd avenue ave lane ln boulevard blvd highway hwy drive dr way
""".split())

_SPLIT = re.compile(r"[^\w-]+")


def fold(s: str) -> str:
    """Lower case without accents (đ -> d, ё -> е, й kept as и: OCR often drops its mark)."""
    s = s.lower().replace("đ", "d").replace("ё", "е")
    s = unicodedata.normalize("NFD", s)
    return "".join(c for c in s if unicodedata.category(c) != "Mn")


def core(name: str) -> frozenset[str]:
    words = [w.strip("-") for w in _SPLIT.split(fold(name))]
    return frozenset(w for w in words if w and w not in KIND_WORDS)


def same(a: str, b: str) -> bool:
    """The same street: the same core words, or the shorter name's words all in the other's (one of them long)."""
    ca, cb = core(a), core(b)
    if not ca or not cb:
        return False
    if ca == cb:
        return True
    small, big = (ca, cb) if len(ca) <= len(cb) else (cb, ca)
    return small <= big and any(len(w) >= 4 for w in small)


def matches(road: str, names: list[str]) -> bool:
    return any(same(road, n) for n in names)


NEAR_M = 12.0          # an exit road this close to the named street is that street
CHECK_AT = (15.0, 30.0, 50.0)   # metres out along the exit road where that is checked


def _seg_dist(p, a, b) -> float:
    dx, dy = b[0] - a[0], b[1] - a[1]
    n = dx * dx + dy * dy
    t = 0.0 if n == 0 else max(0.0, min(1.0, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / n))
    return ((p[0] - a[0] - t * dx) ** 2 + (p[1] - a[1] - t * dy) ** 2) ** 0.5


def _point_at(line, m: float):
    for a, b in zip(line, line[1:]):
        L = ((b[0] - a[0]) ** 2 + (b[1] - a[1]) ** 2) ** 0.5
        if L >= m and L > 0:
            t = m / L
            return (a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1]))
        m -= L
    return None


def on_street(road: str, named, near_m: float = NEAR_M):
    """For Junction.find: how far an exit line (metres) runs from a street named `road` (None: not along it).
    named: [(names, line in the same metres)]. None when the banner names no street or the map has none of that name."""
    lines = [ln for names, ln in named if len(ln) >= 2 and matches(road, names)] if road else []
    if not lines:
        return None

    def off(exit_line):
        """Mean metres from the named street at CHECK_AT along the exit, or None (not along it)."""
        pts = [q for q in (_point_at(exit_line, m) for m in CHECK_AT) if q is not None]
        if not pts:
            return None
        d = [min(_seg_dist(p, a, b) for ln in lines for a, b in zip(ln, ln[1:])) for p in pts]
        if sum(1 for x in d if x <= near_m) * 3 < 2 * len(d):
            return None
        return round(sum(d) / len(d), 6)
    return off
