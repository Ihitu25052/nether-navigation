"""Nether Navigation data contract v0 (07_G05_ARCHITECTURE_v0.3, section 4): phone/host -> watch messages.

Every message: type u8, seq u16 LE, flags u8, payload; at most 128 bytes (ABI 1.1 channel limit).
The watch app answers each message with ACK (0x81). Pure Python, no I/O: used by the simulator test,
the virtual-lab runner and, later, as the reference for the iOS encoder.
"""
from __future__ import annotations
from dataclasses import dataclass
import struct

MSG_MAX = 128
MANEUVER, MAP_SEG, ALERT, STATUS, SETTINGS, QUERY, ACK = 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x81
ROADS = 0x07          # v0.1: other roads for the mini map, MAP_SEG layout, PEN_UP between lines
PEN_UP = (-32768, -32768)
MAX_ROAD_POINTS = 240 # watch buffer, separators included
OSM_BASE = 0x08       # v0.2: OpenStreetMap roads in an anchor frame, sent once per anchor; PEN_UP between lines
VIEW = 0x09           # v0.2: anchor -> view transform for the OSM roads, with every map
SCREEN = 0x0A         # v0.3: Google's map shrunk onto the watch, run-length coded classes (raster.py)
SCREEN_PER_MSG = 120  # 128 - 4 header - 4 screen header
MOTION = 0x0B         # v0.4: how the watch turns/zooms the picture, and the rider's speed (the watch moves the map on)
JUNCTION = 0x0C       # v0.4: the next turn's crossing (branch angles, the exit) for the watch's junction view
MAX_BRANCHES = 8
TILE = 0x0D           # v0.5 (app 1.0): one 1024 m square of roads for the watch's own vector map (vector.py)
POSE = 0x0E           # v0.5: where the rider is in the trip frame, heading, speed, the map's scale (about 1/s)
ROUTE = 0x0F          # v0.5: the route ahead in the trip frame
TILES_HELD = 0x82     # v0.5, watch -> phone: what each tile slot holds (after a tile, and on QUERY)
GUIDE = 0x10          # v0.6 (app 1.1): the instruction in Vietnamese, UTF-8, at most 120 bytes (vi_guide.py)
MAX_OSM_POINTS = 1500 # watch buffer, separators included
OSM_PER_MSG = 30      # (128 - 4 header - 4 base header) / 4
KINDS = {"straight": 0, "left": 1, "right": 2, "keep_left": 3, "keep_right": 4, "sharp_left": 5,
         "sharp_right": 6, "uturn": 7, "roundabout": 8, "arrive": 9}
# v0.7 (app 1.2, nav-dyn v15): more of Google's maneuvers (its Directions/Navigation SDK list); older watches
# show these as the nearest of 0..9 (KIND_FALLBACK). keep_* are drawn as a fork.
KINDS.update({"slight_left": 10, "slight_right": 11, "merge": 12, "ramp_left": 13, "ramp_right": 14, "ferry": 15,
              "dest_left": 16, "dest_right": 17})
KIND_FALLBACK = {10: 3, 11: 4, 12: 0, 13: 3, 14: 4, 15: 0, 16: 9, 17: 9}
ALERTS = {"pre_turn": 1, "turn_now": 2, "reroute": 3, "arrive": 4, "gps_lost": 5}
STATES = {"enroute": 0, "rerouting": 1, "stopped": 2, "arrived": 3, "no_gps": 4}
ROAD_MAX = 26          # the watch shows at most 26 characters (16 px each, built-in ASCII font)
POINTS_PER_SEG = 30    # (128 - 4 header - 4 map header) / 4
MAX_POINTS = 64        # watch buffer

_VI = str.maketrans("àáạảãâầấậẩẫăằắặẳẵèéẹẻẽêềếệểễìíịỉĩòóọỏõôồốộổỗơờớợởỡùúụủũưừứựửữỳýỵỷỹđ"
                    "ÀÁẠẢÃÂẦẤẬẨẪĂẰẮẶẲẴÈÉẸẺẼÊỀẾỆỂỄÌÍỊỈĨÒÓỌỎÕÔỒỐỘỔỖƠỜỚỢỞỠÙÚỤỦŨƯỪỨỰỬỮỲÝỴỶỸĐ",
                    "aaaaaaaaaaaaaaaaaeeeeeeeeeeeiiiiiooooooooooooooooouuuuuuuuuuuyyyyyd"
                    "AAAAAAAAAAAAAAAAAEEEEEEEEEEEIIIIIOOOOOOOOOOOOOOOOOUUUUUUUUUUUYYYYYD")


def ascii_road(name: str) -> bytes:
    """Vietnamese street name -> watch-safe ASCII (diacritics dropped, unknown -> '?'), max ROAD_MAX."""
    out = name.translate(_VI)
    return bytes(c if 0x20 <= c < 0x7F else 0x3F for c in out.encode("ascii", "replace"))[:ROAD_MAX]


class Encoder:
    def __init__(self, start: int = 0):
        self.seq = start & 0xFFFF

    def _msg(self, kind: int, payload: bytes, flags: int = 0) -> bytes:
        m = struct.pack("<BHB", kind, self.seq, flags) + payload
        self.seq = (self.seq + 1) & 0xFFFF
        if len(m) > MSG_MAX:
            raise ValueError(f"message of {len(m)} bytes")
        return m

    def maneuver(self, kind: str, dist_m: int, road: str = "", exit_no: int = 0, step_total_m: int = 0,
                 new_step: bool = False) -> bytes:
        if not 0 <= dist_m <= 0xFFFFFFFF:
            raise ValueError("distance out of range")
        r = ascii_road(road)
        return self._msg(MANEUVER, struct.pack("<BBIIB", KINDS[kind], exit_no, dist_m, step_total_m, len(r)) + r,
                         1 if new_step else 0)

    def map_segments(self, points: list[tuple[int, int]], scale_m: int) -> list[bytes]:
        """Route ahead as metres (x right, y forward) relative to the rider, already heading-up."""
        pts = [(max(-32768, min(32767, int(x))), max(-32768, min(32767, int(y)))) for x, y in points][:MAX_POINTS]
        if len(pts) < 2:
            raise ValueError("a route line needs two points")
        chunks = [pts[i:i + POINTS_PER_SEG] for i in range(0, len(pts), POINTS_PER_SEG)]
        out = []
        for part, chunk in enumerate(chunks):
            body = struct.pack("<BHB", (part << 4) | len(chunks), scale_m, len(chunk))
            body += b"".join(struct.pack("<hh", x, y) for x, y in chunk)
            out.append(self._msg(MAP_SEG, body))
        return out

    def roads(self, lines: list[list[tuple[int, int]]], scale_m: int) -> list[bytes]:
        """Other roads (metres, same frame as the route), drawn faintly under it; PEN_UP between lines.
        An empty list clears them. Old watch apps ignore the type."""
        pts: list[tuple[int, int]] = []
        for ln in lines:
            ln = [(max(-32767, min(32767, int(x))), max(-32767, min(32767, int(y)))) for x, y in ln]
            if len(ln) < 2 or len(pts) + len(ln) + (1 if pts else 0) > MAX_ROAD_POINTS:
                continue
            if pts:
                pts.append(PEN_UP)
            pts += ln
        chunks = [pts[i:i + POINTS_PER_SEG] for i in range(0, len(pts), POINTS_PER_SEG)] or [[]]
        out = []
        for part, chunk in enumerate(chunks):
            body = struct.pack("<BHB", (part << 4) | len(chunks), scale_m, len(chunk))
            body += b"".join(struct.pack("<hh", x, y) for x, y in chunk)
            out.append(self._msg(ROADS, body))
        return out

    def osm_base(self, anchor: int, lines: list[list[tuple[int, int]]]) -> list[bytes]:
        """body: anchor u8, part u8, parts u8, n u8, n x (i16 x, i16 y) metres east/north of the anchor.
        The watch keeps the base once every part of it has come, in order."""
        pts: list[tuple[int, int]] = []
        for ln in lines:
            ln = [(max(-32767, min(32767, int(x))), max(-32767, min(32767, int(y)))) for x, y in ln]
            if len(ln) < 2 or len(pts) + len(ln) + (1 if pts else 0) > MAX_OSM_POINTS:
                continue
            if pts:
                pts.append(PEN_UP)
            pts += ln
        chunks = [pts[i:i + OSM_PER_MSG] for i in range(0, len(pts), OSM_PER_MSG)] or [[]]
        if len(chunks) > 255:
            raise ValueError("base too big")
        return [self._msg(OSM_BASE, struct.pack("<BBBB", anchor, part, len(chunks), len(c))
                          + b"".join(struct.pack("<hh", x, y) for x, y in c))
                for part, c in enumerate(chunks)]

    def view(self, anchor: int, show: bool, a: int = 0, b: int = 0, ux: int = 0, uy: int = 0) -> bytes:
        """body: anchor u8, show u8, a i16, b i16, ux i16, uy i16: view = ((a x - b y) / 4096 + ux,
        (b x + a y) / 4096 + uy) in the map's metres; show 0 hides the OSM roads."""
        return self._msg(VIEW, struct.pack("<BBhhhh", anchor, int(show), a, b, ux, uy))

    def screen(self, frame: int, data: bytes) -> list[bytes]:
        """body: frame u8, part u8, parts u8, n u8, n bytes of the coded picture (raster.py). The watch shows a
        picture once every part of it has come, in order."""
        chunks = [data[i:i + SCREEN_PER_MSG] for i in range(0, len(data), SCREEN_PER_MSG)] or [b""]
        if len(chunks) > 255:
            raise ValueError("picture too big")
        return [self._msg(SCREEN, struct.pack("<BBBB", frame & 255, part, len(chunks), len(c)) + c)
                for part, c in enumerate(chunks)]

    def motion(self, turn_ddeg: int, zoom16: int, centred: bool, speed_cms: int, age_ms: int, ppm256: int) -> bytes:
        """body: turn i16 (1/10 degree, clockwise: the picture's direction shown straight up), zoom u8 (1/16), centred
        u8 (the picture's rider at the watch's centre, not at 233,300), speed u16 (cm/s), age u16 (ms since the
        phone saw what follows), ppm u16 (picture pixels per metre, 1/256). The watch moves the map down by
        speed * time since it came (the rider rides on between the phone's frames)."""
        return self._msg(MOTION, struct.pack("<hBBHHH", turn_ddeg, max(1, min(255, zoom16)), int(centred),
                                             max(0, min(65535, speed_cms)), max(0, min(65535, age_ms)),
                                             max(0, min(65535, ppm256))))

    def junction(self, ident: int, dist_m: int, angles: list[int], exit_i: int) -> bytes:
        """body: id u8 (0 = none: the watch hides the junction view), dist u16 (metres to the crossing when found),
        n u8, exit u8, n x i16 branch angles in degrees clockwise from straight ahead (the road the rider comes on
        is behind, not listed)."""
        angles = angles[:MAX_BRANCHES]
        return self._msg(JUNCTION, struct.pack("<BHBB", ident & 255, max(0, min(65535, dist_m)), len(angles),
                                               exit_i) + b"".join(struct.pack("<h", a) for a in angles))

    def tile(self, tx: int, ty: int, org: int, ver: int, slot: int, data: bytes) -> list[bytes]:
        """body: tx i16, ty i16 (tile = 1024 m squares of the trip frame), org u8 (trip frame id), ver u8, slot u8,
        part u8, parts u8, then whole records (vector.py). The watch keeps the tile in that slot once every part
        has come, in order, and answers with TILES_HELD."""
        import vector
        bodies = vector.pack(data)
        if len(bodies) > 255:
            raise ValueError("tile too big")
        return [self._msg(TILE, struct.pack("<hhBBBBB", tx, ty, org, ver, slot, part, len(bodies)) + b)
                for part, b in enumerate(bodies)]

    def pose(self, org: int, x_dm: int, y_dm: int, head_ddeg: int, speed_cms: int, age_ms: int, scale_m: int,
             flags: int = 0) -> bytes:
        """body: org u8, x i32, y i32 (decimetres east/north of the trip origin), heading u16 (1/10 degree clockwise
        from north), speed u16 (cm/s), age u16 (ms since the fix), scale u16 (metres across 200 px), flags u8."""
        return self._msg(POSE, struct.pack("<BiiHHHHB", org, x_dm, y_dm, head_ddeg % 3600,
                                           max(0, min(65535, speed_cms)), max(0, min(65535, age_ms)),
                                           max(1, min(65535, scale_m)), flags))

    def route(self, org: int, rid: int, pts: list[tuple[int, int]]) -> list[bytes]:
        """body: org u8, id u8, part u8, parts u8, n u8, bx i32, by i32 (metres, trip frame), n x (i16, i16) metres
        from (bx, by). No points: the watch clears the route."""
        import vector
        pts = pts[:vector.ROUTE_MAX]
        chunks = [pts[i:i + vector.ROUTE_PER_MSG] for i in range(0, len(pts), vector.ROUTE_PER_MSG)] or [[]]
        bx, by = pts[0] if pts else (0, 0)
        return [self._msg(ROUTE, struct.pack("<BBBBBii", org, rid, part, len(chunks), len(c), bx, by)
                          + b"".join(struct.pack("<hh", max(-32768, min(32767, x - bx)),
                                                 max(-32768, min(32767, y - by))) for x, y in c))
                for part, c in enumerate(chunks)]

    def alert(self, pattern: str) -> bytes:
        return self._msg(ALERT, bytes([ALERTS[pattern]]))

    def status(self, state: str, eta_min: int = 0, remain_m: int = 0, source: int = 0) -> bytes:
        return self._msg(STATUS, struct.pack("<BHIB", STATES[state], eta_min, remain_m, source))

    def settings(self, vibrate: bool, units: int = 0, pre_m: int = 200, now_m: int = 30,
                 sound: bool | None = None) -> bytes:
        """sound (v0.3): turn beeps from the watch's speaker; None leaves the byte out (v0.2 body)."""
        body = struct.pack("<BBHH", int(vibrate), units, pre_m, now_m)
        return self._msg(SETTINGS, body + (b"" if sound is None else bytes([int(sound)])))

    def guide(self, text: str) -> bytes:
        """body: UTF-8, at most 120 bytes, cut at a whole letter; empty = no instruction."""
        import vi_guide
        return self._msg(GUIDE, vi_guide.cut(text).encode("utf-8"))

    def query(self) -> bytes:
        return self._msg(QUERY, b"")


@dataclass(frozen=True)
class Ack:
    seq: int
    stale: bool
    vibrate_on: bool
    played: int
    suppressed: int
    msgs: int
    map_view: bool
    kind: int
    dist_m: int
    state: int
    map_points: int
    failed: int


def parse_ack(data: bytes) -> Ack:
    if len(data) != 21 or data[0] != ACK:
        raise ValueError(f"not an ACK: {data.hex()}")
    seq, stale, vib, played, supp, msgs, view, kind, dist, state, npts, failed = struct.unpack("<HBBHHHBBIBBH", data[1:])
    return Ack(seq, bool(stale), bool(vib), played, supp, msgs, bool(view), kind, dist, state, npts, failed)


def parse_tiles_held(data: bytes) -> tuple[int, list[tuple[int, int, int]]]:
    """TILES_HELD: 0x82, org u8, slots u8, then per slot tx i16, ty i16, ver u8 (0 = empty)."""
    if len(data) < 3 or data[0] != TILES_HELD or len(data) != 3 + 5 * data[2]:
        raise ValueError(f"not TILES_HELD: {data.hex()}")
    return data[1], [struct.unpack_from("<hhB", data, 3 + 5 * i) for i in range(data[2])]


class Alerter:
    """Phone-side rule for wrist alerts: one pre-turn pulse below pre_m, one turn-now pulse below now_m, per step."""

    def __init__(self, pre_m: int = 200, now_m: int = 30):
        self.pre_m, self.now_m = pre_m, now_m
        self.step = None
        self.sent = set()

    def update(self, step_id, dist_m: int) -> str | None:
        if step_id != self.step:
            self.step, self.sent = step_id, set()
        for name, limit in (("turn_now", self.now_m), ("pre_turn", self.pre_m)):
            if dist_m <= limit:
                if name in self.sent:
                    return None
                self.sent.update({name, "pre_turn"})
                return name
        return None


def map_pixel(point: tuple[int, int], scale_m: int) -> tuple[int, int]:
    """Where the watch draws a route point (mirrors nav_dyn.rs map_xy: rider at 233,300; scale_m = 200 px)."""
    s = max(1, scale_m)
    return 233 + int(point[0] * 200 / s), 300 - int(point[1] * 200 / s)
