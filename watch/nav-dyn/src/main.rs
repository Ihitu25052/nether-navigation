//! Nether Navigation — nav-dyn (Stage 04A R01, gate G06; v0.1 adds other roads on the mini map, v0.2 the
//! OpenStreetMap layer, v0.3 Google's shrunk map (SCREEN), turn beeps, buzzing until the turn (paused when standing),
//! v0.4 (app 0.9) the picture turned/zoomed by the phone's MOTION, the map moved on between frames by the rider's
//! speed, the junction view near a turn (JUNCTION), a countdown bar, the arrow centred when there are no metres.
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

    const RING: u16 = 0x3186; // distance rings, rays with no road (48,48,48)
    const RING_TEXT: u16 = 0x7bcf;
    const RADAR_ROAD: u16 = 0x3186; // roads under the radar rays, dim (48,48,48)
    const RINGS_M: [u32; 6] = [25, 50, 100, 200, 500, 1000];
    const LABEL_PX: i64 = 72;
    // Views a tap cycles through: 2 = turn, map. Rings (2) and radar (3) are kept in the code but hidden:
    // Master wanted the ray idea as drawing logic, not on the screen (2026-12-20).
    const VIEWS: u8 = 2;
    const RAYS: u32 = 24; // radar: one ray every 15 degrees
    const RADAR_SKIP_M: u32 = 20; // the road under the rider is not "the nearest road"

    pub const STALE_MS: u32 = 5000;
    const MAX_POINTS: usize = 64;
    const MAX_ROAD_POINTS: usize = 240;
    const PEN_UP: i16 = i16::MIN; // (PEN_UP, PEN_UP) between two road lines
    const MAX_OSM: usize = 1500; // OSM base, separators included (6 KB: a static, off the 8 KiB stack)
    static mut OSM: [(i16, i16); MAX_OSM] = [(0, 0); MAX_OSM];
    // v10: the next base comes into a second buffer while the shown one stays (no blank map on the way)
    static mut OSM_B: [(i16, i16); MAX_OSM] = [(0, 0); MAX_OSM];
    // Google's shrunk map (SCREEN, contract v0.3): run-length coded cells; one being received, one shown
    const MAX_SCREEN: usize = 6000;
    const SCR_CELL: i32 = 3;
    const SCR_GRID: i32 = 155;
    static mut SCR_IN: [u8; MAX_SCREEN] = [0; MAX_SCREEN];
    static mut SCR: [u8; MAX_SCREEN] = [0; MAX_SCREEN];
    /// The picture decoded, 2 bits a cell (4 cells a byte), row by row: sampled when the picture is turned/zoomed.
    const SCR_CELLS: usize = (SCR_GRID * SCR_GRID) as usize;
    static mut SCR_DEC: [u8; SCR_CELLS / 4 + 1] = [0; SCR_CELLS / 4 + 1];
    // classes 1 other, 2 road, 3 route (0 = background, black)
    // Turn beep: 2 kHz at 16 kHz (8 samples a period), 90 ms, with a short fade at both ends. Filled at start; the
    // loader reads PCM only from statics.
    const TONE_SAMPLES: usize = 1440;
    static mut TONE: [u8; TONE_SAMPLES * 2] = [0; TONE_SAMPLES * 2];
    const SCR_COLOURS: [u16; 4] = [0x0000, 0x2124, 0x6390, 0x07ff];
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
    const T_SCREEN: u8 = 0x0A; // contract v0.3
    const T_MOTION: u8 = 0x0B; // contract v0.4
    const T_JUNCTION: u8 = 0x0C; // contract v0.4
    const MAX_BRANCHES: usize = 8;
    /// The map moves on by the rider's speed for at most this long after the phone's last frame.
    const GLIDE_MS: u32 = 1500;
    /// Redraw period while the map moves on (4 a second).
    const GLIDE_STEP_MS: u32 = 250;
    /// The junction view shows from this many metres to the turn.
    const JUNCTION_M: u32 = 150;
    /// The countdown bar runs over the last this many metres.
    const BAR_M: u32 = 200;
    /// sin of 0..=90 degrees in 1/16384
    const SIN_DEG: [i32; 91] = [0, 286, 572, 857, 1143, 1428, 1713, 1997, 2280, 2563, 2845, 3126, 3406, 3686, 3964,
        4240, 4516, 4790, 5063, 5334, 5604, 5872, 6138, 6402, 6664, 6924, 7182, 7438, 7692, 7943, 8192, 8438, 8682,
        8923, 9162, 9397, 9630, 9860, 10087, 10311, 10531, 10749, 10963, 11174, 11381, 11585, 11786, 11982, 12176,
        12365, 12551, 12733, 12911, 13085, 13255, 13421, 13583, 13741, 13894, 14044, 14189, 14330, 14466, 14598,
        14726, 14849, 14968, 15082, 15191, 15296, 15396, 15491, 15582, 15668, 15749, 15826, 15897, 15964, 16026,
        16083, 16135, 16182, 16225, 16262, 16294, 16322, 16344, 16362, 16374, 16382, 16384];

    /// (sin, cos) of a whole number of degrees, in 1/16384.
    pub fn sin_cos(deg: i32) -> (i32, i32) {
        let d = deg.rem_euclid(360);
        let s = |a: i32| -> i32 {
            match a { 0..=90 => SIN_DEG[a as usize], 91..=180 => SIN_DEG[(180 - a) as usize],
                      181..=270 => -SIN_DEG[(a - 180) as usize], _ => -SIN_DEG[(360 - a) as usize] }
        };
        (s(d), s((d + 90).rem_euclid(360)))
    }
    const T_ACK: u8 = 0x81;

    const LABELS: [&str; 10] = ["GO STRAIGHT", "TURN LEFT", "TURN RIGHT", "KEEP LEFT", "KEEP RIGHT",
                                "SHARP LEFT", "SHARP RIGHT", "U-TURN", "ROUNDABOUT", "ARRIVE"];
    const STATES: [&str; 5] = ["EN ROUTE", "REROUTING", "STOPPED", "ARRIVED", "NO GPS"];

    // Vibration patterns: (duty permille, ms) steps, ending with the motor off. 31 Hz = stock motor PWM.
    const HZ: u16 = 31;
    const P_PRE: &[(u16, u32)] = &[(800, 150), (0, 0)];
    const P_LONG: &[(u16, u32)] = &[(800, 400), (0, 0)];
    // At the turn (NOW alert, ~30 m): double pulses again and again until the turn is passed.
    const P_BUZZ: &[(u16, u32)] = &[(800, 150), (0, 120), (800, 150), (0, 350)];
    const BUZZ_MAX_MS: u32 = 20000; // standing still (red light before the turn): stop after this
    const MOVING_MS: u32 = 6000;    // the distance shrank this recently: still riding, keep going
    const BUZZ_CAP_MS: u32 = 90000; // never longer than this
    const BUZZ_STOP_M: u32 = 60;    // a turn this far away (the next one) ends it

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
        osm_anchor: u8,   // the base shown
        osm_ready: bool,
        osm_b: &'static mut [(i16, i16); MAX_OSM], // the base being received
        nosm_b: usize,
        back_anchor: u8,
        osm_part: usize,  // next part expected (usize::MAX: ignoring this base)
        view: (u8, bool, i32, i32, i32, i32), // anchor, show, a, b, ux, uy (anchor -> metres: a, b in 1/4096)
        view_ms: u32,
        scr_in: &'static mut [u8; MAX_SCREEN],
        scr: &'static mut [u8; MAX_SCREEN],
        scr_frame: u8,
        scr_part: usize,
        scr_in_len: usize,
        scr_len: usize,
        scr_ms: u32,
        // v0.4 MOTION: the picture's turn (1/10 degree), zoom (1/16), centred, the rider's speed (cm/s), the
        // picture's pixels per metre (1/256), and when the phone saw it (ms, the watch's clock)
        turn_dd: i32,
        zoom16: i32,
        centred: bool,
        speed_cms: i32,
        ppm256: i32,
        seen_ms: u32,
        // v0.4 JUNCTION
        j_id: u8,
        j_n: usize,
        j_exit: usize,
        j_angles: [i16; MAX_BRANCHES],
        j_ms: u32,
        drawn_ms: u32,
        glide: i32, // decimetres, set by draw()
        scale_m: u16,
        vibrate_on: bool,
        stale: bool,
        last_ms: u32,
        mode: u8, // 0 turn, 1 map, 2 map + distance rings, 3 radar (tap / crown cycles)
        played: u16,
        suppressed: u16,
        failed: u16,
        msgs: u16,
        pattern: &'static [(u16, u32)],
        step: usize,
        step_end: u32,
        buzz_from: Option<u32>, // continuous vibration since (ms)
        buzz_paused: bool,      // stood still too long: quiet until the distance shrinks again
        moved_ms: u32,          // when the distance to the turn last shrank
        sound_on: bool,
        audio: i8, // 0 not opened, 1 open, -1 the loader cannot play sound (only vibration then)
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

    /// Direction k of n, clockwise from straight ahead (up), as screen (dx, dy) in 1/1024.
    pub fn ray_dir(k: u32, n: u32) -> (i32, i32) {
        // sin over a quarter turn in 1/1024, every 3.75 degrees (n divides 96)
        const SIN: [i32; 25] = [0, 67, 134, 200, 265, 329, 392, 453, 512, 569, 623, 675, 724, 770, 812, 851,
                                887, 918, 946, 970, 989, 1004, 1015, 1022, 1024];
        let i = (k * (96 / n)) % 96; // index in 96ths of a turn
        let (q, r) = (i / 24, (i % 24) as usize);
        let (s, c) = (SIN[r], SIN[24 - r]);
        match q { 0 => (s, -c), 1 => (c, s), 2 => (-s, c), _ => (-c, -s) }
    }

    /// Pixels from the rider to the edge of the round map along (dx, dy) in 1/1024.
    pub fn edge_px(dx: i32, dy: i32) -> i64 {
        let (ox, oy) = ((ME_X - MAP_CX) as i64, (ME_Y - MAP_CY) as i64);
        let (dx, dy) = (dx as i64, dy as i64);
        // |o + t d/1024|^2 = R^2, t >= 0
        let b = ox * dx + oy * dy; // * 1024
        let disc = b * b - (ox * ox + oy * oy - MAP_R2 as i64) * 1024 * 1024;
        (isqrt(disc) - b) / 1024
    }

    fn isqrt(v: i64) -> i64 {
        if v <= 0 { return 0; }
        let mut x = v; let mut y = (x + 1) / 2;
        while y < x { x = y; y = (x + v / x) / 2; }
        x
    }

    /// Close roads warm, far roads cool.
    fn radar_colour(m: i64) -> u16 {
        if m < 30 { 0xfa20 } else if m < 60 { 0xfd20 } else if m < 120 { 0xffe0 } else { 0x37ed }
    }

    fn fill_tone() {
        const WAVE: [i32; 8] = [0, 724, 1024, 724, 0, -724, -1024, -724]; // sin in 1/1024
        let t = unsafe { &mut *&raw mut TONE };
        for i in 0..TONE_SAMPLES {
            let fade = (i.min(TONE_SAMPLES - 1 - i) as i32).min(160); // 10 ms in and out
            let v = (WAVE[i % 8] * 22 * fade / 160) as i16; // about 2/3 of full scale
            t[2 * i..2 * i + 2].copy_from_slice(&v.to_le_bytes());
        }
    }

    const FOOT_Y: i16 = 348;
    /// MANEUVER distance unknown (Google's "toward ..." banner): no metres shown.
    const NO_DIST: u32 = u32::MAX;

    /// A small turn arrow centred on (cx, cy): straight up, or a shaft up bending left/right (mode as arrow_mode),
    /// u-turn bends back down.
    fn mini_arrow(api: &Api, cx: i16, cy: i16, mode: usize, uturn: bool, c: u16) {
        if mode == 1 {
            api.rect(cx - 6, cy - 12, 12, 46, c);
            for i in 0..22i16 { api.rect(cx - i, cy - 34 + i, (2 * i + 1) as u16, 1, c); }
            return;
        }
        let s: i16 = if mode == 0 { -1 } else { 1 };
        // shaft up from the bottom to the bend
        api.rect(cx - 6 - s * 12, cy - 8, 12, 42, c);
        // across to the head
        let (x0, x1) = if uturn { (cx - 16, cx + 16) } else if s > 0 { (cx - 18, cx + 10) } else { (cx - 10, cx + 18) };
        api.rect(x0, cy - 14, (x1 - x0) as u16, 12, c);
        if uturn {
            // back down on the other side, head pointing down
            api.rect(cx + s * 4 - 6 + s * 6, cy - 14, 12, 34, c);
            for i in 0..18i16 { api.rect(cx + s * 10 - i, cy + 38 - i, (2 * i + 1) as u16, 1, c); }
            return;
        }
        // head pointing left or right
        for i in 0..22i16 {
            let x = if s > 0 { cx + 31 - i } else { cx - 31 + i };
            api.rect(x, cy - 8 - i, 1, (2 * i + 1) as u16, c);
        }
    }

    /// Big metres (the 7-segment digits), left edge at x, top at y; km with one decimal from 1000 m.
    fn distance_at(api: &Api, x0: i16, y: i16, d: u32, color: u16) {
        let (n, km) = distance_parts(d);
        let count: i16 = if n >= 100 { 3 } else if n >= 10 || km { 2 } else { 1 };
        let mut x = x0;
        let mut div = 10u32.pow(count as u32 - 1);
        for i in 0..count {
            if km && i == count - 1 { api.rect(x, y + 56, 6, 6, color); x += 12; }
            digit(api, x, y, n / div, color);
            x += 48;
            if div > 1 { div /= 10; }
        }
        api.text(x, y + 44, if km { "km" } else { "m" }, MUTED);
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
            if self.dist != NO_DIST { distance(api, self.dist, if self.stale { GREY } else { WHITE }); }
            center(api, 365, self.label().as_str(), WHITE);
            let road = core::str::from_utf8(&self.road[..self.road_len]).unwrap_or("");
            center(api, 401, road, MUTED);
        }

        fn map_xy(&self, p: (i16, i16)) -> (i32, i32) {
            let s = self.scale_m.max(1) as i32;
            let g = self.glide;
            (ME_X + p.0 as i32 * MAP_PX / s, ME_Y - (p.1 as i32 * 10 - g) * MAP_PX / (s * 10))
        }

        /// Decimetres the rider rode on since the phone saw this map (the map moves down by that).
        fn glide_dm(&self, api: &Api) -> i32 {
            if self.speed_cms < 100 || self.stale { return 0; }
            let dt = api.now().wrapping_sub(self.seen_ms).min(GLIDE_MS) as i32;
            self.speed_cms * dt / 10000
        }

        fn gliding(&self, api: &Api) -> bool {
            self.mode > 0 && self.speed_cms >= 100 && !self.stale
                && api.now().wrapping_sub(self.seen_ms) < GLIDE_MS + GLIDE_STEP_MS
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
            (ME_X + mx * MAP_PX / s, ME_Y - (my * 10 - self.glide) * MAP_PX / (s * 10))
        }

        /// Every road segment on the screen in pixels (OSM/Apple base, Google roads, then the route), with
        /// its layer: 0 base, 1 Google road, 2 route.
        fn segments(&self, api: &Api, mut f: impl FnMut((i32, i32), (i32, i32), u8)) {
            let fresh = |t: u32| api.now().wrapping_sub(t) < ROADS_MS;
            if self.osm_ready && self.view.1 && self.view.0 == self.osm_anchor && !self.stale && fresh(self.view_ms) {
                let mut prev: Option<(i32, i32)> = None;
                for i in 0..self.nosm {
                    let p = self.osm[i];
                    if p.0 == PEN_UP { prev = None; continue; }
                    let q = self.osm_xy(p);
                    if let Some(o) = prev { f(o, q, 0); }
                    prev = Some(q);
                }
            }
            if self.roads_ready && !self.stale && fresh(self.roads_ms) {
                for i in 1..self.nroads {
                    let (a, b) = (self.roads[i - 1], self.roads[i]);
                    if a.0 == PEN_UP || b.0 == PEN_UP { continue; }
                    f(self.map_xy(a), self.map_xy(b), 1);
                }
            }
            for i in 1..self.npoints { f(self.map_xy(self.points[i - 1]), self.map_xy(self.points[i]), 2); }
        }

        fn rider(&self, api: &Api) {
            for i in 0..16i16 { api.rect(ME_X as i16 - i / 2, ME_Y as i16 - 8 + i, (i + 1) as u16, 1, WHITE); }
        }

        fn screen_fresh(&self, api: &Api) -> bool {
            self.scr_len > 0 && !self.stale && api.now().wrapping_sub(self.scr_ms) < ROADS_MS
        }

        /// Google's shrunk map: one rect per run of cells; turned, zoomed or moved on through the decoded cells.
        fn draw_screen(&self, api: &Api) {
            let plain = self.turn_dd == 0 && self.zoom16 == 16 && !self.centred && self.glide == 0;
            if !plain { return self.draw_screen_turned(api); }
            let (mut x, mut y) = (0i32, 0i32);
            for &b in &self.scr[..self.scr_len] {
                let (v, n) = ((b >> 6) as usize, (b & 63) as i32 + 1);
                if v != 0 && y < SCR_GRID {
                    api.rect((x * SCR_CELL) as i16, (y * SCR_CELL) as i16, (n * SCR_CELL) as u16, SCR_CELL as u16,
                             SCR_COLOURS[v]);
                }
                x += n;
                if x >= SCR_GRID { x = 0; y += 1; }
            }
            self.rider(api);
            self.footer(api);
        }

        fn rider_spot(&self) -> (i32, i32) { if self.centred { (MAP_CX, MAP_CY) } else { (ME_X, ME_Y) } }

        /// Watch pixel (X, Y) shows picture pixel S + R(turn) (X - D, Y - D + glide) / zoom, D the rider on the
        /// watch and S the rider in the picture (the same spot): the phone's angle is the picture's direction
        /// shown straight up (contract v0.4 MOTION).
        fn draw_screen_turned(&self, api: &Api) {
            let dec: &[u8] = unsafe { &*&raw const SCR_DEC };
            let (sn, cs) = sin_cos((self.turn_dd + if self.turn_dd >= 0 { 5 } else { -5 }) / 10);
            let (dx0, dy0) = self.rider_spot();
            let z = self.zoom16.max(1);
            // picture pixels the rider moved on: glide (dm) * ppm/256 * zoom/16 / 10, in watch pixels
            let m = self.glide * self.ppm256 * z / (256 * 16 * 10);
            let r2 = (MAP_R2 as i32 - 1).max(0);
            for j in 0..SCR_GRID {
                let y = j * SCR_CELL + SCR_CELL / 2;
                let (mut run_v, mut run_x) = (0u8, 0i32);
                for i in 0..=SCR_GRID {
                    let x = i * SCR_CELL + SCR_CELL / 2;
                    let mut v = 0u8;
                    let (ex, ey) = (x - MAP_CX, y - MAP_CY);
                    if i < SCR_GRID && ex * ex + ey * ey <= r2 {
                        let (dx, dy) = (x - dx0, y - dy0 - m);
                        let gx = (dx * cs - dy * sn) * 16 / z;
                        let gy = (dx * sn + dy * cs) * 16 / z;
                        let px = dx0 + (gx >> 14);
                        let py = dy0 + (gy >> 14);
                        if px >= 0 && py >= 0 {
                            // the cell and its right and lower neighbours, the highest class wins (route, road,
                            // other): a turned one-cell road would otherwise come out dotted
                            let (ci, cj) = (px / SCR_CELL, py / SCR_CELL);
                            for (di, dj) in [(0, 0), (1, 0), (0, 1)] {
                                let (a, b) = (ci + di, cj + dj);
                                if a < SCR_GRID && b < SCR_GRID {
                                    let k = (b * SCR_GRID + a) as usize;
                                    v = v.max((dec[k / 4] >> ((k % 4) * 2)) & 3);
                                }
                            }
                        }
                    }
                    if v != run_v || i == SCR_GRID {
                        if run_v != 0 {
                            api.rect((run_x * SCR_CELL) as i16, (j * SCR_CELL) as i16, ((i - run_x) * SCR_CELL) as u16,
                                     SCR_CELL as u16, SCR_COLOURS[run_v as usize]);
                        }
                        run_v = v;
                        run_x = i;
                    }
                }
            }
            let (rx, ry) = self.rider_spot();
            for i in 0..16i16 { api.rect(rx as i16 - i / 2, ry as i16 - 8 + i, (i + 1) as u16, 1, WHITE); }
            self.footer(api);
        }

        fn junction_fresh(&self, api: &Api) -> bool {
            self.j_id != 0 && self.j_n > 0 && !self.stale && self.dist != NO_DIST && self.dist <= JUNCTION_M
                && api.now().wrapping_sub(self.j_ms) < ROADS_MS * 2
        }

        /// The crossing alone (contract v0.4 JUNCTION): the road the rider comes on from the bottom, every branch,
        /// the one to take in the route colour with a head, the rider placed by the metres left.
        fn draw_junction(&self, api: &Api) {
            const NX: i32 = 233;
            const NY: i32 = 175;
            const ARM: i32 = 150;
            const BACK: i32 = 160; // px for JUNCTION_M metres
            let ry = NY + (self.dist.min(JUNCTION_M) as i32) * BACK / JUNCTION_M as i32;
            self.segment_px(api, (NX, NY + BACK + 20), (NX, NY), 6, ROAD);
            for k in 0..self.j_n {
                if k == self.j_exit { continue; }
                let (sn, cs) = sin_cos(self.j_angles[k] as i32);
                self.segment_px(api, (NX, NY), (NX + ARM * sn / 16384, NY - ARM * cs / 16384), 6, ROAD);
            }
            let c = CYAN;
            self.segment_px(api, (NX, ry), (NX, NY), 5, c);
            if self.j_exit < self.j_n {
                let (sn, cs) = sin_cos(self.j_angles[self.j_exit] as i32);
                let (ex, ey) = (NX + ARM * sn / 16384, NY - ARM * cs / 16384);
                self.segment_px(api, (NX, NY), (ex, ey), 5, c);
                // a head at the end: two short strokes back at +-140 degrees
                for side in [-1i32, 1] {
                    let (s2, c2) = sin_cos(self.j_angles[self.j_exit] as i32 + side * 150);
                    self.segment_px(api, (ex, ey), (ex + 34 * s2 / 16384, ey - 34 * c2 / 16384), 5, c);
                }
            }
            for i in 0..16i16 { api.rect(NX as i16 - i / 2, ry as i16 - 8 + i, (i + 1) as u16, 1, WHITE); }
            self.footer(api);
        }

        fn draw_map(&self, api: &Api, rings: bool) {
            if self.junction_fresh(api) { return self.draw_junction(api); }
            if self.screen_fresh(api) { return self.draw_screen(api); }
            let c = if self.stale { GREY } else { CYAN };
            if rings { self.draw_rings(api); }
            self.segments(api, |a, b, layer| match layer {
                0 => self.segment_px(api, a, b, 1, OSM_ROAD),
                1 => self.segment_px(api, a, b, 1, ROAD),
                _ => self.segment_px(api, a, b, 3, c),
            });
            if rings { self.ring_labels(api); }
            self.rider(api);
            self.footer(api);
        }

        /// Rings ME..d metres for the nice distances that fit the round map at the current scale.
        fn rings(&self) -> impl Iterator<Item = (u32, i32)> + '_ {
            let s = self.scale_m.max(1) as i32;
            RINGS_M.iter().map(move |&d| (d, d as i32 * MAP_PX / s)).filter(|&(_, r)| (16..=215).contains(&r))
        }

        fn draw_rings(&self, api: &Api) {
            for (_, r) in self.rings() {
                for k in 0..RAYS * 4 {
                    let (dx, dy) = ray_dir(k, RAYS * 4);
                    let (x, y) = (ME_X + r * dx / 1024, ME_Y + r * dy / 1024);
                    let (ex, ey) = (x - MAP_CX, y - MAP_CY);
                    if ex * ex + ey * ey <= MAP_R2 { api.rect(x as i16 - 1, y as i16 - 1, 3, 3, RING); }
                }
            }
        }

        fn ring_labels(&self, api: &Api) {
            for (d, r) in self.rings() {
                let mut l = Line::new();
                let _ = write!(l, "{}", d);
                // up-left of the rider (45 degrees), outside the ring
                let x = ME_X - r * 724 / 1024 - l.len as i32 * 16;
                let y = ME_Y - r * 724 / 1024 - 22;
                let (ex, ey) = (x - MAP_CX, y - MAP_CY);
                if ex * ex + ey * ey <= MAP_R2 { api.text(x as i16, y as i16, l.as_str(), RING_TEXT); }
            }
        }

        /// Radar: from the rider, the nearest road in each of RAYS directions (roads under the rider skipped).
        fn draw_radar(&self, api: &Api) {
            let s = self.scale_m.max(1) as i64;
            let skip = (RADAR_SKIP_M as i64 * MAP_PX as i64 / s).max(3); // pixels
            let mut hit = [0i64; RAYS as usize]; // pixels * 16; 0 = none
            let mut edge = [0i64; RAYS as usize];
            for k in 0..RAYS {
                let (dx, dy) = ray_dir(k, RAYS);
                edge[k as usize] = edge_px(dx, dy) * 16;
            }
            let c = if self.stale { GREY } else { CYAN };
            self.segments(api, |a, b, layer| {
                if layer == 2 { self.segment_px(api, a, b, 1, c); }
                else { self.segment_px(api, a, b, 1, RADAR_ROAD); }
                let (ax, ay) = ((a.0 - ME_X) as i64, (a.1 - ME_Y) as i64);
                let (ex, ey) = ((b.0 - a.0) as i64, (b.1 - a.1) as i64);
                for k in 0..RAYS {
                    let (dx, dy) = ray_dir(k, RAYS);
                    let (dx, dy) = (dx as i64, dy as i64);
                    // ME + t d = a + u e, d in 1/1024: denom = d x e
                    let den = dx * ey - dy * ex;
                    if den == 0 { continue; }
                    let tn = ax * ey - ay * ex; // t = tn * 1024 / den (pixels)
                    let un = ax * dy - ay * dx; // u = un / den
                    let (tn, un, den) = if den < 0 { (-tn, -un, -den) } else { (tn, un, den) };
                    if un < 0 || un > den || tn <= 0 { continue; }
                    let t16 = tn * 1024 * 16 / den;
                    if t16 < skip * 16 || t16 >= edge[k as usize] { continue; }
                    let h = &mut hit[k as usize];
                    if *h == 0 || t16 < *h { *h = t16; }
                }
            });
            for k in 0..RAYS {
                let (dx, dy) = ray_dir(k, RAYS);
                let t = hit[k as usize];
                let far = if t == 0 { edge[k as usize] } else { t };
                let col = if t == 0 { RING } else { radar_colour(t * s as i64 / (MAP_PX as i64 * 16)) };
                let (x1, y1) = (ME_X + (far * dx as i64 / (1024 * 16)) as i32, ME_Y + (far * dy as i64 / (1024 * 16)) as i32);
                self.segment_px(api, (ME_X, ME_Y), (x1, y1), if t == 0 { 0 } else { 1 }, col);
                if t != 0 { api.rect(x1 as i16 - 4, y1 as i16 - 4, 9, 9, col); }
            }
            // metres on every third ray (45 degrees), past its end and at least LABEL_PX out
            for k in (0..RAYS).step_by(3) {
                let t = hit[k as usize];
                if t == 0 { continue; }
                let (dx, dy) = ray_dir(k, RAYS);
                let m = (t * s as i64 / (MAP_PX as i64 * 16)) as u32;
                let mut l = Line::new();
                let _ = write!(l, "{}", m);
                let far = (t / 16 + 22).max(LABEL_PX);
                let (x, y) = (ME_X + (far * dx as i64 / 1024) as i32, ME_Y + (far * dy as i64 / 1024) as i32);
                let x = (x - l.len as i32 * 8).clamp(40, 426 - l.len as i32 * 16);
                let y = (y - 8).clamp(120, 350);
                api.text(x as i16, y as i16, l.as_str(), WHITE);
            }
            self.rider(api);
            self.header(api);
        }

        /// Map views: a black band at the bottom with a big turn arrow on the left and big metres on the right
        /// (Master, 2026-12-20: the label was too small; the distance must be readable at a glance).
        fn footer(&self, api: &Api) {
            for y in FOOT_Y..440i16 {
                // the band follows the round screen
                let dy = (y - 233) as i32;
                let half = isqrt((233 * 233 - dy * dy).max(0) as i64) as i16;
                api.rect(233 - half, y, (2 * half) as u16, 1, BLACK);
            }
            api.rect(0, FOOT_Y, 466, 2, MUTED);
            // countdown: the line above the band turns into a green bar that shrinks to the turn (Master, 0.9)
            if !self.stale && self.dist != NO_DIST && self.dist <= BAR_M && self.kind != 0 {
                let dy = (FOOT_Y - 233) as i32;
                let half = isqrt((233 * 233 - dy * dy) as i64) as i32;
                let w = (2 * half * self.dist as i32 / BAR_M as i32).max(6);
                api.rect((233 - w / 2) as i16, FOOT_Y - 3, w as u16, 8, MINT);
            }
            if self.stale { banner(api); }
            let c = if self.stale { GREY } else { MINT };
            // no metres (Google's "toward ..." banner): the arrow alone, in the middle (Master, 0.9)
            let ax = if self.dist == NO_DIST { 233 } else { 128 };
            mini_arrow(api, ax, FOOT_Y + 44, arrow_mode(self.kind), self.kind == 7, c);
            if self.dist != NO_DIST { distance_at(api, 184, FOOT_Y + 10, self.dist, if self.stale { GREY } else { WHITE }); }
        }

        fn header(&self, api: &Api) {
            if self.stale { banner(api); }
            let mut l = Line::new();
            let (n, km) = distance_parts(self.dist);
            let _ = if km { write!(l, "{}.{} km", n / 10, n % 10) } else { write!(l, "{} m", n) };
            center(api, 96, l.as_str(), WHITE);
            center(api, 380, self.label().as_str(), MUTED);
        }

        /// The decoded picture for draw_screen_turned (2 bits a cell).
        fn decode_screen(&mut self) {
            let dec: &mut [u8] = unsafe { &mut *&raw mut SCR_DEC };
            dec.fill(0);
            let mut k = 0usize;
            for &b in &self.scr[..self.scr_len] {
                let (v, n) = (b >> 6, (b & 63) as usize + 1);
                if v != 0 {
                    for c in k..(k + n).min(SCR_CELLS) { dec[c / 4] |= v << ((c % 4) * 2); }
                }
                k += n;
                if k >= SCR_CELLS { break; }
            }
        }

        fn draw(&mut self, api: &Api) {
            self.glide = if self.gliding(api) { self.glide_dm(api) } else { 0 };
            self.drawn_ms = api.now();
            api.rect(0, 0, api.width, api.height, BLACK);
            if !self.have_maneuver {
                center(api, 200, "NETHER NAV", MUTED);
                center(api, 240, "WAITING FOR", WHITE);
                center(api, 272, "PHONE", WHITE);
            } else if self.mode == 3 && self.map_ready {
                self.draw_radar(api);
            } else if self.mode > 0 && (self.map_ready || self.screen_fresh(api)) {
                self.draw_map(api, self.mode == 2);
            } else {
                self.draw_turn(api);
            }
            api.show();
        }

        fn store(&self, api: &Api) {
            let _ = api.save(&[b'N', 2, self.vibrate_on as u8, self.sound_on as u8]);
        }

        fn duty(&self, d: u16) -> u16 { if self.vibrate_on { d } else { 0 } }

        /// One beep from the watch's speaker (when sound is on and the loader can play it).
        fn beep(&mut self, api: &Api) {
            if !self.sound_on || self.audio < 0 { return; }
            let tone: &'static [u8] = unsafe { &*&raw const TONE };
            if self.audio == 0 {
                if api.audio_open(16) != 0 { self.audio = -1; return; }
                self.audio = 1;
            }
            if api.audio_write(tone) == -107 {
                // closed by a pause (call, notification): open again once
                if api.audio_open(16) != 0 { self.audio = -1; return; }
                let _ = api.audio_write(tone);
            }
        }

        fn alert(&mut self, api: &Api, pattern: u8) {
            let p = match pattern { 1 => P_PRE, 2 | 3 => P_BUZZ, _ => P_LONG };
            if !self.vibrate_on && !self.sound_on { self.suppressed = self.suppressed.wrapping_add(1); return; }
            self.buzz_from = if p == P_BUZZ { Some(api.now()) } else { None };
            self.buzz_paused = false;
            self.moved_ms = api.now();
            self.beep(api);
            let rc = api.vibrate(self.duty(p[0].0), HZ);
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
            if self.step >= self.pattern.len() {
                let moving = now.wrapping_sub(self.moved_ms) < MOVING_MS;
                let buzzing = self.buzz_from.is_some_and(|t| {
                    let age = now.wrapping_sub(t);
                    age < BUZZ_CAP_MS && (age < BUZZ_MAX_MS || moving)
                });
                if !buzzing && self.pattern == P_BUZZ
                    && self.buzz_from.is_some_and(|t| now.wrapping_sub(t) < BUZZ_CAP_MS) {
                    // standing still: go quiet but keep the turn; moving again wakes it (T_MANEUVER)
                    self.buzz_paused = true;
                    self.pattern = &[]; let _ = api.vibrate(0, HZ); return None;
                }
                if buzzing && self.pattern == P_BUZZ {
                    self.step = 0;
                    self.beep(api);
                    let _ = api.vibrate(self.duty(P_BUZZ[0].0), HZ);
                    self.step_end = now.wrapping_add(P_BUZZ[0].1);
                    return Some(P_BUZZ[0].1);
                }
                self.buzz_from = None;
                self.pattern = &[]; let _ = api.vibrate(0, HZ); return None;
            }
            let (duty, ms) = self.pattern[self.step];
            let _ = api.vibrate(self.duty(duty), HZ);
            if ms == 0 { self.pattern = &[]; return None; }
            self.step_end = now.wrapping_add(ms);
            Some(ms)
        }

        fn motor_off(&mut self, api: &Api) { self.buzz_from = None; self.buzz_paused = false; self.pattern = &[]; let _ = api.vibrate(0, HZ); }

        /// Applies one host message; true if the screen must be redrawn.
        fn apply(&mut self, api: &Api, m: &[u8]) -> bool {
            if m.len() < 4 { return false; }
            let (t, body) = (m[0], &m[4..]);
            match t {
                T_MANEUVER if body.len() >= 11 => {
                    // the turn is behind us: a new kind of turn, or the next one far away
                    let d = le32(body, 2);
                    if self.buzz_from.is_some() && (body[0].min(9) != self.kind || d > BUZZ_STOP_M) {
                        self.motor_off(api);
                    } else if self.have_maneuver && d < self.dist {
                        self.moved_ms = api.now();
                        let alive = self.buzz_from.is_some_and(|t| api.now().wrapping_sub(t) < BUZZ_CAP_MS);
                        if self.buzz_paused && alive {
                            // riding again toward the turn: buzz again
                            self.buzz_paused = false;
                            self.beep(api);
                            self.pattern = P_BUZZ; self.step = 0;
                            self.step_end = api.now().wrapping_add(P_BUZZ[0].1);
                            let _ = api.vibrate(self.duty(P_BUZZ[0].0), HZ);
                        }
                    }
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
                    if count > 0 && self.building == count as usize { self.map_ready = true; return self.mode > 0; }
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
                        return self.mode > 0 && self.map_ready;
                    }
                    false
                }
                T_OSM_BASE if body.len() >= 4 => {
                    let (anchor, part, parts) = (body[0], body[1] as usize, body[2] as usize);
                    let n = (body[3] as usize).min((body.len() - 4) / 4);
                    if part == 0 {
                        // the shown base again (a periodic resend): nothing to do
                        let same = self.osm_ready && anchor == self.osm_anchor;
                        self.back_anchor = anchor; self.nosm_b = 0;
                        self.osm_part = if same { usize::MAX } else { 0 };
                    }
                    if anchor != self.back_anchor || part != self.osm_part { return false; } // lost a part: next base
                    for i in 0..n {
                        if self.nosm_b < MAX_OSM {
                            let o = 4 + i * 4;
                            self.osm_b[self.nosm_b] = (le16(body, o) as i16, le16(body, o + 2) as i16);
                            self.nosm_b += 1;
                        }
                    }
                    self.osm_part += 1;
                    if parts > 0 && self.osm_part == parts {
                        core::mem::swap(&mut self.osm, &mut self.osm_b);
                        self.nosm = self.nosm_b;
                        self.osm_anchor = anchor;
                        self.osm_ready = true;
                        self.osm_part = usize::MAX;
                    }
                    false
                }
                T_SCREEN if body.len() >= 4 => {
                    let (frame, part, parts) = (body[0], body[1] as usize, body[2] as usize);
                    let n = (body[3] as usize).min(body.len() - 4);
                    if part == 0 { self.scr_frame = frame; self.scr_part = 0; self.scr_in_len = 0; }
                    if frame != self.scr_frame || part != self.scr_part { return false; } // lost a part: next picture
                    if self.scr_in_len + n > MAX_SCREEN { self.scr_part = usize::MAX; return false; }
                    self.scr_in[self.scr_in_len..self.scr_in_len + n].copy_from_slice(&body[4..4 + n]);
                    self.scr_in_len += n;
                    self.scr_part += 1;
                    if parts > 0 && self.scr_part == parts {
                        self.scr[..self.scr_in_len].copy_from_slice(&self.scr_in[..self.scr_in_len]);
                        self.scr_len = self.scr_in_len;
                        self.scr_ms = api.now();
                        self.decode_screen();
                        return self.mode > 0;
                    }
                    false
                }
                T_VIEW if body.len() >= 10 => {
                    self.view = (body[0], body[1] != 0, le16(body, 2) as i16 as i32, le16(body, 4) as i16 as i32,
                                 le16(body, 6) as i16 as i32, le16(body, 8) as i16 as i32);
                    self.view_ms = api.now();
                    false // the map that follows redraws
                }
                T_MOTION if body.len() >= 10 => {
                    self.turn_dd = le16(body, 0) as i16 as i32;
                    self.zoom16 = (body[2] as i32).max(1);
                    self.centred = body[3] != 0;
                    self.speed_cms = le16(body, 4) as i32;
                    self.seen_ms = api.now().wrapping_sub(le16(body, 6) as u32);
                    self.ppm256 = le16(body, 8) as i32;
                    false // the picture or map that follows redraws
                }
                T_JUNCTION if body.len() >= 5 => {
                    self.j_id = body[0];
                    self.j_n = (body[3] as usize).min(MAX_BRANCHES).min((body.len() - 5) / 2);
                    self.j_exit = body[4] as usize;
                    for k in 0..self.j_n { self.j_angles[k] = le16(body, 5 + 2 * k) as i16; }
                    self.j_ms = api.now();
                    self.mode > 0 && self.dist != NO_DIST && self.dist <= JUNCTION_M
                }
                T_ALERT if !body.is_empty() => { self.alert(api, body[0]); false }
                T_STATUS if body.len() >= 7 => {
                    self.state = body[0]; self.eta_min = le16(body, 1); self.remain_m = le32(body, 3);
                    self.have_maneuver
                }
                T_SETTINGS if !body.is_empty() => {
                    let on = body[0] != 0;
                    // v0.3: byte 6 = sound (older phones send 6 bytes: sound stays as it was)
                    let sound = if body.len() >= 7 { body[6] != 0 } else { self.sound_on };
                    if on != self.vibrate_on || sound != self.sound_on {
                        self.vibrate_on = on;
                        self.sound_on = sound;
                        if !on && !sound { self.motor_off(api); }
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
            b[11] = self.mode;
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
            osm: unsafe { &mut *&raw mut OSM }, nosm: 0, osm_anchor: 0, osm_ready: false,
            osm_b: unsafe { &mut *&raw mut OSM_B }, nosm_b: 0, back_anchor: 0, osm_part: usize::MAX,
            view: (0, false, 4096, 0, 0, 0), view_ms: 0,
            scr_in: unsafe { &mut *&raw mut SCR_IN }, scr: unsafe { &mut *&raw mut SCR },
            scr_frame: 0, scr_part: 0, scr_in_len: 0, scr_len: 0, scr_ms: 0,
            turn_dd: 0, zoom16: 16, centred: false, speed_cms: 0, ppm256: 0, seen_ms: 0,
            j_id: 0, j_n: 0, j_exit: 0, j_angles: [0; MAX_BRANCHES], j_ms: 0, drawn_ms: 0, glide: 0,
            scale_m: 300, vibrate_on: true, stale: false, last_ms: api.now(), mode: 0,
            played: 0, suppressed: 0, failed: 0, msgs: 0, pattern: &[], step: 0, step_end: 0, buzz_from: None, buzz_paused: false, moved_ms: 0, sound_on: true, audio: 0,
        };
        let mut stored = [0u8; 8];
        let got = api.load(&mut stored);
        if got >= 3 && stored[0] == b'N' && (stored[1] == 1 || stored[1] == 2) { nav.vibrate_on = stored[2] != 0; }
        if got >= 4 && stored[0] == b'N' && stored[1] == 2 { nav.sound_on = stored[3] != 0; }
        fill_tone();
        api.keep_screen_on(true);
        nav.draw(api);
        let mut buf = [0u8; MSG_MAX];
        loop {
            let motor_wait = nav.motor_tick(api);
            let gliding = nav.gliding(api);
            let wait = motor_wait.unwrap_or(500).min(if gliding { GLIDE_STEP_MS } else { 500 });
            let event = api.event(wait);
            let mut redraw = false;
            match event.map(|e| e.kind) {
                Some(BUTTON) => { nav.motor_off(api); api.keep_screen_on(false); return 0; }
                // a tap while it buzzes only stops the buzz; otherwise it changes the view
                Some(TOUCH_DOWN) | Some(CROWN) if nav.buzz_from.is_some() => nav.motor_off(api),
                Some(TOUCH_DOWN) | Some(CROWN) => { nav.mode = (nav.mode + 1) % VIEWS; redraw = true; }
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
            // the rider rides on between the phone's frames: move the map a few times a second
            if gliding && api.now().wrapping_sub(nav.drawn_ms) >= GLIDE_STEP_MS { redraw = true; }
            if redraw { nav.draw(api); }
        }
    }
}
