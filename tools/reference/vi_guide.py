"""The instruction line for the top of the watch (contract v0.6 GUIDE), in Vietnamese.

Google's banner (read from the screen) or Apple's step text goes in; Russian street names come out in Latin letters
with the street kind in Vietnamese in front ("ул. Кольская" -> "phố Kolskaya"), and a verb from the arrow is put in
front when the banner has none ("về phía ..." -> "Đi thẳng về phía ...").
Swift twin: ios/NavCore/Sources/NavCore/ViGuide.swift (byte-compared through vi-guide-golden.json).
"""
from __future__ import annotations

import re

GUIDE_MAX = 120   # bytes of UTF-8 the watch keeps

_LAT = {"а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ё": "yo", "ж": "zh", "з": "z", "и": "i",
        "й": "y", "к": "k", "л": "l", "м": "m", "н": "n", "о": "o", "п": "p", "р": "r", "с": "s", "т": "t",
        "у": "u", "ф": "f", "х": "kh", "ц": "ts", "ч": "ch", "ш": "sh", "щ": "shch", "ъ": "", "ы": "y", "ь": "",
        "э": "e", "ю": "yu", "я": "ya", "і": "i", "ї": "yi", "є": "ye", "ґ": "g"}

# Russian street kinds (as written on signs and in Google) -> Vietnamese, put in front of the name
_KINDS = [("улица", "phố"), ("ул.", "phố"), ("ул", "phố"), ("проспект", "đại lộ"), ("просп.", "đại lộ"),
          ("пр-т", "đại lộ"), ("бульвар", "đại lộ"), ("бул.", "đại lộ"), ("б-р", "đại lộ"), ("шоссе", "xa lộ"),
          ("ш.", "xa lộ"), ("переулок", "ngõ"), ("пер.", "ngõ"), ("проезд", "đường nhánh"), ("пр.", "đường nhánh"),
          ("набережная", "bờ kè"), ("наб.", "bờ kè"), ("площадь", "quảng trường"), ("пл.", "quảng trường"),
          ("тупик", "ngõ cụt"), ("аллея", "lối đi"), ("мост", "cầu"), ("тоннель", "hầm"), ("дорога", "đường")]

VERBS = {0: "Đi thẳng", 1: "Rẽ trái", 2: "Rẽ phải", 3: "Đi chếch trái", 4: "Đi chếch phải", 5: "Rẽ gấp trái",
         6: "Rẽ gấp phải", 7: "Quay đầu", 8: "Vào vòng xuyến", 9: "Đến nơi"}

_VERB_RE = re.compile(r"^(?:đi |rẽ|quay|chếch|giữ|nhập|tiếp tục|vào |ra |tại |ở |đến|tới|theo|bám|lên|xuống|hướng về)",
                      re.IGNORECASE)
# Apple's steps when the phone is in English: the verb comes from the arrow, the road is what follows "onto"/"toward"
_EN_RE = re.compile(r"^(?:turn|keep|bear|continue|head|make|take|merge|exit|go|slight|sharp|at|use|stay|arrive)\b(.*)$",
                    re.IGNORECASE)
_EN_ROAD_RE = re.compile(r"\b(onto|on|to|toward|towards|into|at)\s+(.+)$", re.IGNORECASE)
_TOWARD_RE = re.compile(r"^(?:về phía|hướng về|toward|towards)\s+", re.IGNORECASE)
_CYR = re.compile(r"[\u0400-\u04FF]")
_VI_LETTER = re.compile(r"[\u00C0-\u024F\u1E00-\u1EFF]")


def translit(word: str) -> str:
    out = []
    for ch in word:
        lo = ch.lower()
        if lo in _LAT:
            t = _LAT[lo]
            if ch != lo and t:
                t = t[0].upper() + t[1:]
            out.append(t)
        else:
            out.append(ch)
    return "".join(out)


def _kind(token: str) -> str | None:
    lo = token.lower()
    for ru, vi in _KINDS:
        if lo == ru:
            return vi
    return None


def street(text: str) -> str:
    """Every run of Russian words: its street kind moved in front in Vietnamese, the rest in Latin letters."""
    words = text.split()
    out: list[str] = []
    i = 0
    while i < len(words):
        if not _CYR.search(words[i]):
            out.append(words[i])
            i += 1
            continue
        j = i
        while j < len(words) and (_CYR.search(words[j]) or re.fullmatch(r"[\d\-–.,]+", words[j])):
            j += 1
            if words[j - 1][-1:] in ",;":   # "Ярославское ш., МКАД": two names
                break
        run = words[i:j]
        trail = ""
        if run[-1][-1:] in ",;":
            trail, run[-1] = run[-1][-1], run[-1][:-1]
        kind = None
        rest = []
        for w in run:
            k = _kind(w) if kind is None else None
            if k:
                kind = k
            else:
                rest.append(translit(w))
        name = " ".join(rest)
        out.append(((kind + " " + name) if kind and name else (kind or name)) + trail)
        i = j
    return " ".join(x for x in out if x)


def cut(text: str, limit: int = GUIDE_MAX) -> str:
    b = text.encode("utf-8")
    if len(b) <= limit:
        return text
    return b[:limit].decode("utf-8", "ignore")


def guide(instruction: str, road: str, kind: int, exit_no: int = 0) -> str:
    """The line for the watch: Google's/Apple's instruction, Russian names in Latin, a verb in front if none."""
    t = " ".join((instruction or "").split())
    if not t:
        t = " ".join((road or "").split())
    en = _EN_RE.match(t)
    if en:
        r = _EN_ROAD_RE.search(en.group(1))
        t = "" if r is None else (("về phía " if r.group(1).lower().startswith("toward") else "") + r.group(2))
    t = street(t)
    verb = VERBS.get(kind, "")
    if kind == 8 and exit_no > 0:
        verb += f", lối ra thứ {exit_no}"
    if not t:
        out = verb
    elif _TOWARD_RE.match(t):
        out = f"{verb} {t[0].lower()}{t[1:]}" if verb else t
    elif _VERB_RE.match(t):
        out = t
    elif verb and kind != 9:
        out = f"{verb} {'theo' if kind == 0 else 'vào'} {t}"
    else:
        out = t if not verb else f"{verb}: {t}"
    out = out.strip()
    return cut(out[:1].upper() + out[1:])


def merge_ocr(vi: str, ru: str) -> str:
    """One banner line read twice (Vietnamese, then Russian letters): the Vietnamese reading, with its tail taken from
    the Russian reading where that tail is all Russian words ("về phía" + "ул. Кольская"). A word with Vietnamese
    letters (ạ ẽ ơ đ ...) is never replaced."""
    vw, rw = vi.split(), ru.split()
    last_vi = max((i for i, w in enumerate(vw) if _VI_LETTER.search(w)), default=-1)
    for i in range(last_vi + 1, len(rw)):
        tail = rw[i:]
        if all(_CYR.search(w) or re.fullmatch(r"[\d\-–.,]+", w) for w in tail) and _CYR.search(tail[0]):
            return " ".join(vw[:i] + tail)
    return vi
