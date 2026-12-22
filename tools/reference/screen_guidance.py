"""Google-screen reports -> contract v0 messages: Python twin of ios/NavCore ScreenGuidance (golden.json "screen")."""
from __future__ import annotations
from dataclasses import dataclass, field

import gscreen as g
import osm
import vi_guide
from navcontract import Alerter, Encoder

SOURCE_GOOGLE_SCREEN = 2


@dataclass
class Report:
    """What the broadcast extension sends per frame (ScreenReport in Swift)."""
    width: int
    height: int
    banner: bool
    arrow: str | None
    then_arrow: str | None
    banner_lines: list[str]
    footer_lines: list[str]
    puck: tuple[float, float] | None
    route: list[tuple[int, int]] = field(default_factory=list)
    roads: list[list[tuple[int, int]]] = field(default_factory=list)

    def screen(self) -> g.Screen:
        return g.Screen(arrow=self.arrow, then_arrow=self.then_arrow, puck=self.puck, route_px=list(self.route),
                        roads_px=[list(ln) for ln in self.roads])


class ScreenGuidance:
    STATUS_EVERY = 5
    ROADS_EVERY = 2  # roads change slowly: every 2nd map (1 s at 2 fps) keeps the link free
    MAP_SCALE = 500  # metres across 200 px of the watch: about what Google shows on the phone

    def __init__(self, encoder: Encoder | None = None, pre_m: int = 200, now_m: int = 30, map_scale: int | None = None):
        self.enc = encoder or Encoder()
        self.map_scale = map_scale or self.MAP_SCALE
        self.alerter = Alerter(pre_m, now_m)
        self.kind = "straight"
        self.exit_no = 0
        self.dist: int | None = None
        self.road = ""
        self.then_kind = None
        self.footer = g.Footer(None, None, None)
        self.state = "enroute"
        self.m_per_px = g.DEFAULT_M_PER_PX
        self.step = 0
        self.n = 0
        self.maps = 0
        self.layer = osm.Layer()
        self.rider: tuple[float, float, float] | None = None  # lat, lon, course (deg clockwise from north)
        self.base_at = -10 ** 9
        self.fit: osm.Fit | None = None

    BASE_EVERY = 60  # frames (30 s at 2 fps): the base again, in case the watch lost a part or restarted

    def set_rider(self, lat: float, lon: float, course: float | None):
        """The phone's GPS fix; course None when standing (the last one is kept)."""
        c = course if course is not None else (self.rider[2] if self.rider else 0.0)
        self.rider = (lat, lon, c)

    def _osm(self, scr: g.Screen, width: int) -> tuple[list[bytes], bool]:
        """Base (when due) and VIEW for this frame; True when the OSM layer shows (Google sends only extras)."""
        L = self.layer
        if not self.rider or not L.ways or not scr.puck:
            return [], False
        lat, lon, course = self.rider
        out = []
        if L.reanchor(lat, lon) or self.n - self.base_at >= self.BASE_EVERY:
            out += self.enc.osm_base(L.anchor_id, L.base)
            self.base_at = self.n
        samples = osm.screen_samples(scr, width, self.m_per_px)
        f = osm.fit(samples, L.grid, L.last) if L.last else None
        if not f or not f.ok:
            rider = osm.enu(lat, lon, *L.anchor)
            s0 = L.last.s if L.last else 1.0
            f = osm.fit_best(samples, L.grid, osm.guess(rider, course, s0))
        self.fit = f
        if not f.ok:
            L.last = None
            out.append(self.enc.view(L.anchor_id, False))
            return out, False
        L.last = f.sim
        out.append(self.enc.view(L.anchor_id, True, *osm.view(f.sim, osm.align_angle(scr, width, self.m_per_px))))
        return out, True

    def update(self, rep: Report) -> list[bytes]:
        if not rep.banner:
            return []
        self.n += 1
        out: list[bytes] = []
        scr = rep.screen()
        text = g.parse_banner(rep.banner_lines)
        self.footer = g.parse_footer(rep.footer_lines)
        # the banner's words name the maneuver finer than the arrow icon does (slight, sharp, roundabout exit ...)
        named, exit_no = vi_guide.banner_kind(text.instruction, rep.arrow)
        new_kind = named or self.kind
        self.exit_no = exit_no
        prev = self.state
        is_new = self.n == 1 or text.road != self.road or new_kind != self.kind
        if text.dist_m is not None and self.dist is not None and text.dist_m > self.dist + 50:
            is_new = True
        if is_new:
            self.step += 1
        self.kind, self.road, self.then_kind = new_kind, text.road, rep.then_arrow
        if text.dist_m is not None:
            self.dist = text.dist_m
        elif is_new:
            self.dist = None
        elif self.dist is not None and self.dist <= 60:
            self.dist = 0
        r = self.footer.remain_m
        if r is not None and r <= 30:
            self.state = "arrived"
        elif self.state == "arrived":
            self.state = "enroute"
        if self.state == "arrived":
            if prev != "arrived":
                out.append(self.enc.maneuver("arrive", 0, self.road, new_step=True))
                out.append(self.enc.alert("arrive"))
        else:
            out.append(self.enc.maneuver(self.kind, 0xFFFFFFFF if self.dist is None else max(0, self.dist), self.road,
                                         exit_no=self.exit_no, new_step=is_new))
            if self.dist is not None and self.kind != "straight":
                a = self.alerter.update(self.step, self.dist)
                if a:
                    out.append(self.enc.alert(a))
            k = g.estimate_scale(scr, rep.width, self.dist)
            if k is not None:
                self.m_per_px = 0.5 * self.m_per_px + 0.5 * k
            pts = g.map_metres(scr, rep.width, self.m_per_px)
            if len(pts) >= 2:
                osm_msgs, shown = self._osm(scr, rep.width)
                out += osm_msgs  # VIEW before the map: the map's last part redraws with it
                out += self.enc.map_segments(pts, self.map_scale)
                self.maps += 1
                if self.maps % self.ROADS_EVERY == 1:
                    if shown:  # only Google's roads that OSM lacks
                        scr = g.Screen(puck=scr.puck, route_px=scr.route_px,
                                       roads_px=osm.extras(scr, rep.width, self.m_per_px, self.layer.grid,
                                                           self.layer.last))
                    out += self.enc.roads(g.road_metres(scr, rep.width, self.m_per_px, self.map_scale), self.map_scale)
        if self.state != prev or self.n % self.STATUS_EVERY == 1:
            out.append(self.enc.status(self.state, min(0xFFFF, self.footer.eta_min or 0),
                                       min(0xFFFFFFFF, r or 0), SOURCE_GOOGLE_SCREEN))
        return out


def synthetic_trip() -> list[Report]:
    """A right turn onto Liên Hà as Google shows it (frames v1-v3 of Master's recording), then a long straight and
    arrival. Pixel routes on a 390x844 screen, marker at (195, 650)."""
    up_right = [(195, 640), (195, 560), (195, 480), (260, 470), (330, 460)]
    near = [(205, 620), (260, 615), (320, 612), (380, 610), (389, 610)]
    straight = [(195, 640), (195, 560), (195, 480), (195, 400), (195, 320)]
    rows = [("right", ["Liên Hà", "800", "m"], "47 phút", "30 km · 21:44", up_right),
            ("right", ["180m", "Liên Hà"], "46 phút", "29 km · 21:44", up_right),
            ("right", ["40m", "Liên Hà"], "45 phút", "29 km · 21:44", near),
            ("right", ["Liên Hà"], "45 phút", "29 km · 21:43", near),
            ("straight", ["1,2 km", "Đi thẳng"], "44 phút", "28 km · 21:43", straight),
            ("straight", ["600m", "Đi thẳng"], "43 phút", "28 km · 21:43", straight),
            ("left", ["150m", "Rẽ trái vào Ngõ 233 Liên Hà"], "1 phút", "150 m · 21:43", up_right),
            ("left", ["20m", "Rẽ trái vào Ngõ 233 Liên Hà"], "1 phút", "20 m · 21:44", near)]
    # a cross street at the turn and a side street on the left (pixels, like road_lines)
    roads = [[(60, 470), (195, 472), (389, 455)], [(120, 700), (122, 560), (125, 300)]]
    return [Report(390, 844, True, a, None, lines, [eta, rem], (195.0, 650.0), route, roads if i % 3 != 2 else [])
            for i, (a, lines, eta, rem, route) in enumerate(rows)]
