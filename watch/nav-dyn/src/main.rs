//! Nether Navigation — nav-dyn (Stage 04A R01, gate G06; v0.1 adds other roads on the mini map, v0.2 the
//! OpenStreetMap layer: roads sent once in an anchor frame, moved on the watch by a VIEW transform).
//! Shows navigation pushed by a phone/host over the ABI 1.1 data channel (data contract v0):
//! turn arrow + distance, a route-line mini map, wrist vibration with an off switch, and a
//! NO DATA screen when updates stop. Original code; no external assets. Virtual lab only.
#![cfg_attr(any(target_os = "none", wp2_sim), no_main, cfg_attr(target_os = "none", no_std))]

#[cfg(not(any(target_os = "none", wp2_sim)))]
fn main() {}

#[cfg(any(target_os = "none", wp2_sim))]
mod device {
    use cmf_wp2_app::{Api, BUTTON, CROWN, MESSAGE, MSG_MAX, PAUSE, RESUME, TOUCH_DOWN};
    use core::fmt::Write;

    cmf_wp2_app::entry!(run);

    const BLACK: u16 = 0x0000;
    const WHITE: u16 = 0xffff;
    const MINT: u16 = 0x37ed; // live arrow (same colour as Nav Probe)
    const GREY: u16 = 0x4208; // stale arrow
    const MUTED: u16 = 0x9cf3;
    const RED: u16 = 0xf800; // NO DATA banner
    const CYAN: u16 = 0x07ff; // route line on the mini map
    const ROAD: u16 = 0x6390; // other roads, blue-grey (100,112,132) under the route
    const OSM_ROAD: u16 = 0x52ef; // OpenStreetMap roads (80,92,120): a little darker than Google's

    pub const STALE_MS: u32 = 5000;
    const MAX_POINTS: usize = 64;
    const MAX_ROAD_POINTS: usize = 240;
    const PEN_UP: i16 = i16::MIN; // (PEN_UP, PEN_UP) between two road lines
    const MAX_OSM: usize = 1500; // OSM base, separators included (6 KB: a static, off the 8 KiB stack)
    static mut OSM: [(i16, i16); MAX_OSM] = [(0, 0); MAX_OSM];
    const ROADS_MS: u32 = 6000;  // roads older than this are not drawn (the phone sends them every second)
    const MAP_CX: i32 = 233;
    const MAP_CY: i32 = 233;
    const MAP_R2: i32 = 205 * 205;
    const ME_X: i32 = 233;
    const ME_Y: i32 = 300;
    const MAP_PX: i32 = 200; // scale_m metres span this many pixels

    // Data contract v0 (07_G05_ARCHITECTURE_v0.3, section 4). Header: type u8, seq u16 LE, flags u8.
    const T_MANEUVER: u8 = 0x01;
    const T_MAP_SEG: u8 = 0x02;
    const T_ALERT: u8 = 0x03;
    const T_STATUS: u8 = 0x04;
    const T_SETTINGS: u8 = 0x05;
    const T_QUERY: u8 = 0x06;
    const T_ROADS: u8 = 0x07; // contract v0.1
    const T_OSM_BASE: u8 = 0x08; // contract v0.2
    const T_VIEW: u8 = 0x09; // contract v0.2
    const T_ACK: u8 = 0x81;

    const LABELS: [&str; 10] = ["GO STRAIGHT", "TURN LEFT", "TURN RIGHT", "KEEP LEFT", "KEEP RIGHT",
                                "SHARP LEFT", "SHARP RIGHT", "U-TURN", "ROUNDABOUT", "ARRIVE"];
    const STATES: [&str; 5] = ["EN ROUTE", "REROUTING", "STOPPED", "ARRIVED", "NO GPS"];

    // Vibration patterns: (duty permille, ms) steps, ending with the motor off. 31 Hz = stock motor PWM.
    const HZ: u16 = 31;
    const P_PRE: &[(u16, u32)] = &[(800, 150), (0, 0)];
    const P_NOW: &[(u16, u32)] = &[(800, 150), (0, 120), (800, 150), (0, 0)];
    const P_LONG: &[(u16, u32)] = &[(800, 400), (0, 0)];

    struct Line { buf: [u8; 40], len: usize }
    impl Line {
        fn new() -> Self { Line { buf: [0; 40], len: 0 } }
        fn as_str(&self) -> &str { core::str::from_utf8(&self.buf[..self.len]).unwrap_or("") }
    }
    impl Write for Line {
        fn write_str(&mut self, s: &str) -> core::fmt::Result {
            let n = s.len().min(self.buf.len() - self.len);
            self.buf[self.len..self.len + n].copy_from_slice(&s.as_bytes()[..n]);
            self.len += n;
            Ok(())
        }
    }

    struct Nav {
        have_maneuver: bool,
        kind: u8,
        exit: u8,
        dist: u32,
        road: [u8; 26],
        road_len: usize,
        state: u8,
        eta_min: u16,
        remain_m: u32,
        points: [(i16, i16); MAX_POINTS],
        npoints: usize,
        building: usize,
        map_ready: bool,
        roads: [(i16, i16); MAX_ROAD_POINTS],
        nroads: usize,
        roads_building: usize,
        roads_ready: bool,
        roads_ms: u32,
        osm: &'static mut [(i16, i16); MAX_OSM],
        nosm: usize,
        osm_anchor: u8,   // the base being received or kept
        osm_part: usize,  // next part expected
        osm_ready: bool,
        view: (u8, bool, i32, i32, i32, i32), // anchor, show, a, b, ux, uy (anchor -> metres: a, b in 1/4096)
        view_ms: u32,
        scale_m: u16,
        vibrate_on: bool,
        stale: bool,
        last_ms: u32,
        map_view: bool,
        played: u16,
        suppressed: u16,
        failed: u16,
        msgs: u16,
        pattern: &'static [(u16, u32)],
        step: usize,
        step_end: u32,
    }

    fn le16(b: &[u8], i: usize) -> u16 { u16::from_le_bytes([b[i], b[i + 1]]) }
    fn le32(b: &[u8], i: usize) -> u32 { u32::from_le_bytes([b[i], b[i + 1], b[i + 2], b[i + 3]]) }

    fn center(api: &Api, y: i16, value: &str, color: u16) {
        api.text(233 - (value.len() as i16 * 8), y, value, color);
    }

    fn arrow_rect(api: &Api, mode: usize, x: i16, y: i16, w: u16, h: u16, color: u16) {
        // Same geometry as Nav Probe: rotate around the arrow area's centre (233, 178).
        let (a, b, c, d) = match mode {
            0 => (233 + y - 178, 178 - (x - 233) - w as i16, h, w),
            2 => (233 - (y - 178) - h as i16, 178 + x - 233, h, w),
            _ => (x, y, w, h),
        };
        api.rect(a, b, c, d, color);
    }

    fn arrow(api: &Api, mode: usize, color: u16) {
        for i in 0..76i16 {
            arrow_rect(api, mode, 233 - i, 99 + i, (2 * i + 1) as u16, 1, color);
        }
        arrow_rect(api, mode, 216, 174, 35, 83, color);
    }

    pub fn arrow_mode(kind: u8) -> usize {
        match kind { 1 | 3 | 5 | 7 => 0, 2 | 4 | 6 => 2, _ => 1 }
    }

    fn digit(api: &Api, x: i16, y: i16, n: u32, color: u16) {
        const MASKS: [u8; 10] = [0x3f, 0x06, 0x5b, 0x4f, 0x66, 0x6d, 0x7d, 0x07, 0x7f, 0x6f];
        const SEG: [(i16, i16, u16, u16); 7] = [(7, 0, 27, 6), (34, 6, 6, 25), (34, 37, 6, 25), (7, 62, 27, 6),
                                                (1, 37, 6, 25), (1, 6, 6, 25), (7, 31, 27, 6)];
        let bits = MASKS[(n % 10) as usize];
        for (i, (dx, dy, w, h)) in SEG.iter().enumerate() {
            if bits & (1u8 << i) != 0 { api.rect(x + *dx, y + *dy, *w, *h, color); }
        }
    }

    /// Up to 999 m in metres; from 1000 m as km with one decimal (99.9 km at most).
    pub fn distance_parts(d: u32) -> (u32, bool) {
        if d < 1000 { (d, false) } else { ((d / 100).min(999), true) }
    }

    fn distance(api: &Api, d: u32, color: u16) {
        let (n, km) = distance_parts(d);
        let count: i16 = if n >= 100 { 3 } else if n >= 10 || km { 2 } else { 1 };
        let width = count * 48 + if km { 12 } else { 0 } + 24;
        let x0 = 233 - width / 2;
        let mut x = x0;
        let mut div = 10u32.pow(count as u32 - 1);
        for i in 0..count {
            if km && i == count - 1 { api.rect(x, 333, 6, 6, color); x += 12; }
            digit(api, x, 277, n / div, color);
            x += 48;
            if div > 1 { div /= 10; }
        }
        api.text(x, 320, if km { "km" } else { "m" }, MUTED);
    }

    fn banner(api: &Api) {
        api.rect(133, 36, 200, 40, RED);
        center(api, 48, "NO DATA", BLACK);
    }

    impl Nav {
        fn label(&self) -> Line {
            let mut l = Line::new();
            let k = (self.kind as usize).min(LABELS.len() - 1);
            let _ = write!(l, "{}", LABELS[k]);
            if self.kind == 8 && self.exit > 0 { let _ = write!(l, " {}", self.exit); }
            l
        }

        fn draw_turn(&self, api: &Api) {
            if self.stale { banner(api); } else {
                center(api, 48, STATES[(self.state as usize).min(STATES.len() - 1)], MUTED);
            }
            let c = if self.stale { GREY } else { MINT };
            arrow(api, arrow_mode(self.kind), c);
            distance(api, self.dist, if self.stale { GREY } else { WHITE });
            center(api, 365, self.label().as_str(), WHITE);
            let road = core::str::from_utf8(&self.road[..self.road_len]).unwrap_or("");
            center(api, 401, road, MUTED);
        }

        fn map_xy(&self, p: (i16, i16)) -> (i32, i32) {
            let s = self.scale_m.max(1) as i32;
            (ME_X + p.0 as i32 * MAP_PX / s, ME_Y - p.1 as i32 * MAP_PX / s)
        }

        fn segment(&self, api: &Api, a: (i16, i16), b: (i16, i16), half: i32, c: u16) {
            let (x0, y0) = self.map_xy(a);
            let (x1, y1) = self.map_xy(b);
            self.segment_px(api, (x0, y0), (x1, y1), half, c);
        }

        fn segment_px(&self, api: &Api, (x0, y0): (i32, i32), (x1, y1): (i32, i32), half: i32, c: u16) {
            // both ends past the same side of the round map: nothing to draw
            const R: i32 = 206;
            if (x0 < MAP_CX - R && x1 < MAP_CX - R) || (x0 > MAP_CX + R && x1 > MAP_CX + R)
                || (y0 < MAP_CY - R && y1 < MAP_CY - R) || (y0 > MAP_CY + R && y1 > MAP_CY + R) { return; }
            let steps = ((x1 - x0).abs().max((y1 - y0).abs()) / 3 + 1).min(400);
            let side = (2 * half + 1) as u16;
            for k in 0..=steps {
                let x = x0 + (x1 - x0) * k / steps;
                let y = y0 + (y1 - y0) * k / steps;
                let (dx, dy) = (x - MAP_CX, y - MAP_CY);
                if dx * dx + dy * dy <= MAP_R2 { api.rect((x - half) as i16, (y - half) as i16, side, side, c); }
            }
        }

        /// An OSM base point on the screen, through the VIEW transform.
        fn osm_xy(&self, p: (i16, i16)) -> (i32, i32) {
            let (_, _, a, b, ux, uy) = self.view;
            let (x, y) = (p.0 as i32, p.1 as i32);
            let mx = ((a * x - b * y) >> 12) + ux;
            let my = ((b * x + a * y) >> 12) + uy;
            let s = self.scale_m.max(1) as i32;
            (ME_X + mx * MAP_PX / s, ME_Y - my * MAP_PX / s)
        }

        fn draw_map(&self, api: &Api) {
            let c = if self.stale { GREY } else { CYAN };
            let fresh = |t: u32| api.now().wrapping_sub(t) < ROADS_MS;
            if self.osm_ready && self.view.1 && self.view.0 == self.osm_anchor && !self.stale && fresh(self.view_ms) {
                let mut prev: Option<(i32, i32)> = None;
                for i in 0..self.nosm {
                    let p = self.osm[i];
                    if p.0 == PEN_UP { prev = None; continue; }
                    let q = self.osm_xy(p);
                    if let Some(o) = prev { self.segment_px(api, o, q, 1, OSM_ROAD); }
                    prev = Some(q);
                }
            }
            if self.roads_ready && !self.stale && fresh(self.roads_ms) {
                for i in 1..self.nroads {
                    let (a, b) = (self.roads[i - 1], self.roads[i]);
                    if a.0 == PEN_UP || b.0 == PEN_UP { continue; }
                    self.segment(api, a, b, 1, ROAD);
                }
            }
            for i in 1..self.npoints {
                self.segment(api, self.points[i - 1], self.points[i], 3, c);
            }
            for i in 0..16i16 { api.rect(ME_X as i16 - i / 2, ME_Y as i16 - 8 + i, (i + 1) as u16, 1, WHITE); }
            if self.stale { banner(api); }
            let mut l = Line::new();
            let (n, km) = distance_parts(self.dist);
            let _ = if km { write!(l, "{}.{} km", n / 10, n % 10) } else { write!(l, "{} m", n) };
            center(api, 96, l.as_str(), WHITE);
            center(api, 380, self.label().as_str(), MUTED);
        }

        fn draw(&self, api: &Api) {
            api.rect(0, 0, api.width, api.height, BLACK);
            if !self.have_maneuver {
                center(api, 200, "NETHER NAV", MUTED);
                center(api, 240, "WAITING FOR", WHITE);
                center(api, 272, "PHONE", WHITE);
            } else if self.map_view && self.map_ready {
                self.draw_map(api);
            } else {
                self.draw_turn(api);
            }
            api.show();
        }

        fn store(&self, api: &Api) {
            let _ = api.save(&[b'N', 1, self.vibrate_on as u8]);
        }

        fn alert(&mut self, api: &Api, pattern: u8) {
            let p = match pattern { 1 => P_PRE, 2 | 3 => P_NOW, _ => P_LONG };
            if !self.vibrate_on { self.suppressed = self.suppressed.wrapping_add(1); return; }
            let rc = api.vibrate(p[0].0, HZ);
            if rc == 0 {
                self.played = self.played.wrapping_add(1);
                self.pattern = p; self.step = 0; self.step_end = api.now().wrapping_add(p[0].1);
            } else {
                self.failed = self.failed.wrapping_add(1);
                let _ = api.vibrate(0, HZ);
            }
        }

        /// Advances the running pattern; returns ms until its next step (None when idle).
        fn motor_tick(&mut self, api: &Api) -> Option<u32> {
            if self.pattern.is_empty() { return None; }
            let now = api.now();
            if (now.wrapping_sub(self.step_end) as i32) < 0 { return Some(self.step_end.wrapping_sub(now)); }
            self.step += 1;
            if self.step >= self.pattern.len() { self.pattern = &[]; let _ = api.vibrate(0, HZ); return None; }
            let (duty, ms) = self.pattern[self.step];
            let _ = api.vibrate(duty, HZ);
            if ms == 0 { self.pattern = &[]; return None; }
            self.step_end = now.wrapping_add(ms);
            Some(ms)
        }

        fn motor_off(&mut self, api: &Api) { self.pattern = &[]; let _ = api.vibrate(0, HZ); }

        /// Applies one host message; true if the screen must be redrawn.
        fn apply(&mut self, api: &Api, m: &[u8]) -> bool {
            if m.len() < 4 { return false; }
            let (t, body) = (m[0], &m[4..]);
            match t {
                T_MANEUVER if body.len() >= 11 => {
                    self.have_maneuver = true;
                    self.kind = body[0].min(9);
                    self.exit = body[1];
                    self.dist = le32(body, 2);
                    let n = (body[10] as usize).min(body.len() - 11).min(self.road.len());
                    self.road_len = 0;
                    for &c in &body[11..11 + n] {
                        self.road[self.road_len] = if (0x20..0x7f).contains(&c) { c } else { b'?' };
                        self.road_len += 1;
                    }
                    true
                }
                T_MAP_SEG if body.len() >= 4 => {
                    let (part, count) = (body[0] >> 4, body[0] & 0x0f);
                    let n = (body[3] as usize).min((body.len() - 4) / 4);
                    if part == 0 { self.npoints = 0; self.building = 0; self.map_ready = false; }
                    if part as usize != self.building { return false; } // lost a part: wait for the next map
                    self.scale_m = le16(body, 1);
                    for i in 0..n {
                        if self.npoints < MAX_POINTS {
                            let o = 4 + i * 4;
                            self.points[self.npoints] = (le16(body, o) as i16, le16(body, o + 2) as i16);
                            self.npoints += 1;
                        }
                    }
                    self.building += 1;
                    if count > 0 && self.building == count as usize { self.map_ready = true; return self.map_view; }
                    false
                }
                T_ROADS if body.len() >= 4 => {
                    let (part, count) = (body[0] >> 4, body[0] & 0x0f);
                    let n = (body[3] as usize).min((body.len() - 4) / 4);
                    if part == 0 { self.nroads = 0; self.roads_building = 0; self.roads_ready = false; }
                    if part as usize != self.roads_building { return false; } // lost a part: wait for the next
                    for i in 0..n {
                        if self.nroads < MAX_ROAD_POINTS {
                            let o = 4 + i * 4;
                            self.roads[self.nroads] = (le16(body, o) as i16, le16(body, o + 2) as i16);
                            self.nroads += 1;
                        }
                    }
                    self.roads_building += 1;
                    if count > 0 && self.roads_building == count as usize {
                        self.roads_ready = true;
                        self.roads_ms = api.now();
                        return self.map_view && self.map_ready;
                    }
                    false
                }
                T_OSM_BASE if body.len() >= 4 => {
                    let (anchor, part, parts) = (body[0], body[1] as usize, body[2] as usize);
                    let n = (body[3] as usize).min((body.len() - 4) / 4);
                    if part == 0 { self.osm_anchor = anchor; self.nosm = 0; self.osm_part = 0; self.osm_ready = false; }
                    if anchor != self.osm_anchor || part != self.osm_part { return false; } // lost a part: next base
                    for i in 0..n {
                        if self.nosm < MAX_OSM {
                            let o = 4 + i * 4;
                            self.osm[self.nosm] = (le16(body, o) as i16, le16(body, o + 2) as i16);
                            self.nosm += 1;
                        }
                    }
                    self.osm_part += 1;
                    if parts > 0 && self.osm_part == parts { self.osm_ready = true; }
                    false
                }
                T_VIEW if body.len() >= 10 => {
                    self.view = (body[0], body[1] != 0, le16(body, 2) as i16 as i32, le16(body, 4) as i16 as i32,
                                 le16(body, 6) as i16 as i32, le16(body, 8) as i16 as i32);
                    self.view_ms = api.now();
                    false // the map that follows redraws
                }
                T_ALERT if !body.is_empty() => { self.alert(api, body[0]); false }
                T_STATUS if body.len() >= 7 => {
                    self.state = body[0]; self.eta_min = le16(body, 1); self.remain_m = le32(body, 3);
                    self.have_maneuver
                }
                T_SETTINGS if !body.is_empty() => {
                    let on = body[0] != 0;
                    if on != self.vibrate_on {
                        self.vibrate_on = on;
                        if !on { self.motor_off(api); }
                        self.store(api);
                    }
                    false
                }
                _ => false,
            }
        }

        fn ack(&self, api: &Api, seq: u16) {
            let mut b = [0u8; 21];
            b[0] = T_ACK;
            b[1..3].copy_from_slice(&seq.to_le_bytes());
            b[3] = self.stale as u8;
            b[4] = self.vibrate_on as u8;
            b[5..7].copy_from_slice(&self.played.to_le_bytes());
            b[7..9].copy_from_slice(&self.suppressed.to_le_bytes());
            b[9..11].copy_from_slice(&self.msgs.to_le_bytes());
            b[11] = self.map_view as u8;
            b[12] = self.kind;
            b[13..17].copy_from_slice(&self.dist.to_le_bytes());
            b[17] = self.state;
            b[18] = self.npoints as u8;
            b[19..21].copy_from_slice(&self.failed.to_le_bytes());
            let _ = api.send(&b);
        }
    }

    fn run(api: &'static Api) -> i32 {
        let mut nav = Nav {
            have_maneuver: false, kind: 0, exit: 0, dist: 0, road: [0; 26], road_len: 0, state: 0,
            eta_min: 0, remain_m: 0, points: [(0, 0); MAX_POINTS], npoints: 0, building: 0, map_ready: false,
            roads: [(0, 0); MAX_ROAD_POINTS], nroads: 0, roads_building: 0, roads_ready: false, roads_ms: 0,
            osm: unsafe { &mut *&raw mut OSM }, nosm: 0, osm_anchor: 0, osm_part: 0, osm_ready: false,
            view: (0, false, 4096, 0, 0, 0), view_ms: 0,
            scale_m: 300, vibrate_on: true, stale: false, last_ms: api.now(), map_view: false,
            played: 0, suppressed: 0, failed: 0, msgs: 0, pattern: &[], step: 0, step_end: 0,
        };
        let mut stored = [0u8; 8];
        if api.load(&mut stored) >= 3 && stored[0] == b'N' && stored[1] == 1 { nav.vibrate_on = stored[2] != 0; }
        api.keep_screen_on(true);
        nav.draw(api);
        let mut buf = [0u8; MSG_MAX];
        loop {
            let motor_wait = nav.motor_tick(api);
            let wait = motor_wait.unwrap_or(500).min(500);
            let event = api.event(wait);
            let mut redraw = false;
            match event.map(|e| e.kind) {
                Some(BUTTON) => { nav.motor_off(api); api.keep_screen_on(false); return 0; }
                Some(TOUCH_DOWN) | Some(CROWN) => { nav.map_view = !nav.map_view; redraw = true; }
                Some(PAUSE) => {
                    nav.motor_off(api);
                    loop {
                        match api.event(u32::MAX).map(|e| e.kind) {
                            Some(BUTTON) => { api.keep_screen_on(false); return 0; }
                            Some(RESUME) => break,
                            _ => {}
                        }
                    }
                    redraw = true;
                }
                Some(RESUME) => redraw = true,
                _ => {}
            }
            // Drain the inbox on every turn (a MESSAGE event may have been dropped while the queue was full).
            let _ = MESSAGE;
            while let Some(m) = api.recv(&mut buf) {
                let (len, seq) = (m.len(), if m.len() >= 3 { u16::from_le_bytes([m[1], m[2]]) } else { 0 });
                let mut copy = [0u8; MSG_MAX];
                copy[..len].copy_from_slice(m);
                nav.msgs = nav.msgs.wrapping_add(1);
                if copy[0] != T_QUERY {
                    // QUERY only asks for an ACK: it is not navigation data and does not clear NO DATA.
                    nav.last_ms = api.now();
                    if nav.stale { nav.stale = false; redraw = true; }
                    if nav.apply(api, &copy[..len]) { redraw = true; }
                }
                nav.ack(api, seq);
            }
            if nav.have_maneuver && !nav.stale && api.now().wrapping_sub(nav.last_ms) > STALE_MS {
                nav.stale = true;
                nav.motor_off(api);
                redraw = true;
            }
            if redraw { nav.draw(api); }
        }
    }
}
