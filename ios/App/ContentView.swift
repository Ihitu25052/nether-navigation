import MapKit
import NavCore
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: NavModel
    @State private var showSettings = false
    @State private var camera: MapCameraPosition = .userLocation(followsHeading: true, fallback: .automatic)

    var body: some View {
        VStack(spacing: 0) {
            if model.running { TurnCard() }
            Map(position: $camera) {
                UserAnnotation()
                if !model.usesGoogleScreen, let r = model.mkRoute { MapPolyline(r.polyline).stroke(.cyan, lineWidth: 6) }
                if let d = model.destination { Marker(d.name ?? "Đích", coordinate: d.placemark.coordinate) }
                // Google source: the route ahead the watch draws (Google's line matched to the map)
                if model.usesGoogleScreen, model.shownRoute.count >= 2 {
                    MapPolyline(coordinates: model.shownRoute).stroke(.cyan, lineWidth: 6)
                }
            }
            .mapControls { MapUserLocationButton(); MapCompass() }
            controls
        }
        .sheet(isPresented: $showSettings) { SettingsView().environmentObject(model) }
    }

    @ViewBuilder private var controls: some View {
        if model.usesGoogleScreen { googleControls } else { appleControls }
    }

    private var googleControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !model.running {
                // the destination only lets the phone fetch the OSM route to draw ahead; Google still guides
                destinationField
                if let p = model.planInfo { Text(p).font(.caption).foregroundStyle(.secondary) }
                if let e = model.error { Text(e).font(.footnote).foregroundStyle(.red) }
            }
            HStack {
                BroadcastPicker().frame(width: 44, height: 44)
                VStack(alignment: .leading) {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in Text(screenStatus).font(.headline) }
                    Text("Bấm nút tròn, chọn Nether Nav rồi Bắt đầu phát. Sau đó mở Google Maps và dẫn đường như bình thường.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                watchBadge
                Button { showSettings = true } label: { Image(systemName: "gearshape") }
            }
            if model.running {
                Button(role: .destructive) { model.stop() } label: {
                    Label("Tạm dừng gửi", systemImage: "pause.fill").frame(maxWidth: .infinity)
                }.buttonStyle(.bordered)
            } else if model.lastScreen != nil {
                Button { model.resumeScreen() } label: {
                    Label("Tiếp tục gửi", systemImage: "play.fill").frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent)
            }
        }
        .padding()
        .background(.bar)
    }

    private var screenStatus: String {
        guard let t = model.lastScreen else { return "Chưa đọc màn hình Google Maps" }
        return Date().timeIntervalSince(t) < 5 ? "Đang đọc Google Maps" : "Mất tín hiệu từ Google Maps"
    }

    private var destinationField: some View {
        HStack {
            TextField("Dán link Google Maps hoặc gõ địa điểm", text: $model.destinationText)
                .textFieldStyle(.roundedBorder)
                .submitLabel(.search)
                .onSubmit { Task { await model.findRoute(start: false) } }
            Button { model.pasteDestination() } label: { Image(systemName: "doc.on.clipboard") }
                .accessibilityLabel("Dán")
            if model.usesGoogleScreen, model.busy { ProgressView() }
            if model.usesGoogleScreen, model.destination != nil {
                Button { model.clearRoute() } label: { Image(systemName: "xmark.circle.fill") }
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Xóa điểm đến")
            }
        }
    }

    private var appleControls: some View {
        VStack(spacing: 10) {
            if !model.running { destinationField }
            if let e = model.error { Text(e).font(.footnote).foregroundStyle(.red) }
            HStack {
                if model.busy { ProgressView() }
                if let r = model.mkRoute, !model.running {
                    Text("\(km(Int(r.distance))) · \(Int(r.expectedTravelTime / 60)) phút").font(.subheadline)
                    Button { model.clearRoute() } label: { Image(systemName: "xmark.circle.fill") }
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Xóa tuyến đường")
                }
                Spacer()
                watchBadge
                Button { showSettings = true } label: { Image(systemName: "gearshape") }
            }
            HStack {
                if model.running {
                    Button(role: .destructive) { model.stop() } label: {
                        Label("Dừng", systemImage: "stop.fill").frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent)
                } else {
                    Button { model.start() } label: {
                        Label("Bắt đầu", systemImage: "location.north.line.fill").frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent).disabled(model.mkRoute == nil)
                    Button { model.startDemo() } label: { Label("Chạy thử", systemImage: "play") }
                        .buttonStyle(.bordered).disabled(model.mkRoute == nil)
                }
            }
        }
        .padding()
        .background(.bar)
    }

    private var watchBadge: some View {
        let (icon, color): (String, Color) = switch model.watch.state {
        case .ready: ("applewatch.radiowaves.left.and.right", .green)
        case .connecting: ("applewatch", .orange)
        case .failed: ("applewatch.slash", .red)
        case .off: ("applewatch", .secondary)
        }
        return Image(systemName: icon).foregroundStyle(color)
    }
}

struct TurnCard: View {
    @EnvironmentObject var model: NavModel

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: symbol(model.kind)).font(.system(size: 54, weight: .bold))
                .foregroundStyle(model.state == .noGps ? .gray : .mint)
            VStack(alignment: .leading) {
                if model.usesGoogleScreen && !model.guideShown.isEmpty {
                    // the same Vietnamese line as on the watch
                    Text(model.guideShown).font(.title3.weight(.semibold)).lineLimit(2).minimumScaleFactor(0.7)
                    if model.state != .arrived && model.distKnown {
                        Text(km(model.distM)).font(.system(size: 34, weight: .bold))
                    }
                } else {
                    Text(model.state == .arrived ? "Đã đến" : (model.distKnown ? km(model.distM) : " "))
                        .font(.system(size: 40, weight: .bold))
                    Text(model.road.isEmpty ? " " : model.road).font(.headline).lineLimit(1)
                }
                Text(stateText).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let t = model.thenKind, model.usesGoogleScreen {
                VStack {
                    Text("Sau đó").font(.caption)
                    Image(systemName: symbol(t)).font(.title2)
                }
            }
        }
        .padding()
        .background(Color.black)
        .foregroundStyle(.white)
    }

    private var stateText: String {
        switch model.state {
        case .enroute: "Còn \(km(model.remainM))" + (model.demo ? " · chạy thử" : "")
        case .rerouting: "Đang tìm đường lại…"
        case .noGps: "Mất GPS"
        case .arrived: "Đã đến nơi"
        case .stopped: "Đã dừng"
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: NavModel
    @Environment(\.dismiss) var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Nguồn chỉ đường") {
                    Picker("Nguồn", selection: $model.source) {
                        Text("Apple Maps trong app").tag("apple")
                        Text("Đọc màn hình Google Maps / Yandex").tag("google")
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    Text(model.usesGoogleScreen
                         ? "Google Maps tự tìm đường (có chế độ xe máy). App đọc băng chỉ dẫn, số mét và đường đi trên màn hình qua tính năng phát màn hình của iOS; ảnh không được lưu hay gửi đi đâu. iOS hiện chấm đỏ khi đang phát."
                         : "Apple Maps tìm đường ngay trong app, miễn phí.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if !model.usesGoogleScreen {
                        Toggle("Bản đồ vector trên đồng hồ", isOn: $model.appleVector)
                        if model.appleVector {
                            Text("Đồng hồ tự vẽ đường phố (OpenStreetMap) quanh xe, xoay theo hướng đi, tuyến Apple tô xanh. Dùng được cả với Chạy thử. Cần Nav v13 trên đồng hồ. Dữ liệu bản đồ © OpenStreetMap contributors.")
                                .font(.footnote).foregroundStyle(.secondary)
                            LabeledContent("Bản đồ vector", value: model.vectorInfo)
                            if let f = model.osmFit { LabeledContent("Tải bản đồ", value: f) }
                        }
                    }
                    if model.usesGoogleScreen {
                        Picker("Kiểu bản đồ trên đồng hồ", selection: $model.mapStyle) {
                            Text("Bản đồ vector (đồng hồ tự vẽ)").tag("vector")
                            Text("Ảnh Google thu nhỏ").tag("screen")
                            Text("Apple + OSM khớp theo Google").tag("blend")
                            Text("Vẽ lại đường").tag("roads")
                            Text("Bản đồ tải sẵn, đặt theo GPS").tag("gps")
                        }
                        if model.mapStyle == "vector" {
                            Text("Bản 1.0: iPhone tải đường OpenStreetMap quanh xe, cắt thành ô 1 km và gửi từng ô lên đồng hồ một lần. Sau đó mỗi giây chỉ gửi vị trí, hướng đi và tuyến phía trước; đồng hồ tự vẽ đường (đường lớn vàng, đường thường xám, hẻm xám tối) xoay theo hướng xe. Mũi tên, số mét và tên đường vẫn lấy từ Google. Cần Nav v13 trên đồng hồ. Dữ liệu bản đồ © OpenStreetMap contributors.")
                                .font(.footnote).foregroundStyle(.secondary)
                            LabeledContent("Bản đồ vector", value: model.vectorInfo)
                            if let f = model.osmFit { LabeledContent("Tải bản đồ", value: f) }
                            Text("Có điểm đến (chia sẻ từ Google Maps) thì iPhone tải sẵn cả tuyến OSM cho xe máy, chỉ để vẽ lên đồng hồ. Rẽ ở đâu, rẽ hướng nào, số mét và chữ vẫn theo Google; chỗ nào tuyến xanh của Google khác thì vẽ theo Google, đi lệch tuyến thì tự tải lại.")
                                .font(.footnote).foregroundStyle(.secondary)
                            if let p = model.planInfo { LabeledContent("Tuyến vẽ sẵn", value: p) }
                        } else if model.mapStyle == "screen" {
                            Text("Đồng hồ hiện chính bản đồ Google trên iPhone, thu nhỏ lại (4 màu: nền, toà nhà, đường, tuyến xanh), khoảng 1–2 lần mỗi giây.")
                                .font(.footnote).foregroundStyle(.secondary)
                        } else if model.mapStyle == "blend" {
                            Text("iPhone vẽ bản đồ Apple quanh vị trí, thêm đường OpenStreetMap, rồi xoay và thu phóng theo các đường trên màn hình Google. Tuyến xanh, mũi tên và số mét vẫn lấy từ Google. Khi chưa khớp, đồng hồ hiện ảnh Google thu nhỏ.")
                                .font(.footnote).foregroundStyle(.secondary)
                            LabeledContent("Đường đã có", value: "\(model.osmWays)")
                            if let f = model.osmFit { LabeledContent("Khớp với Google", value: f) }
                            LabeledContent("Đồng hồ đang hiện", value: !model.blendOn ? "ảnh Google (chưa có bản đồ Apple/OSM)"
                                            : model.blendFitted ? "Apple/OSM, khớp theo Google" : "Apple/OSM, đặt theo GPS")
                        } else {
                        if model.mapStyle == "gps" {
                            Text("iPhone tải bản đồ Apple + OpenStreetMap quanh xe (khoảng 1,7 km) và gửi lên đồng hồ một lần, chỉ gửi lại khi xe ra khỏi vùng. Sau đó chỉ gửi vị trí và hướng đi để đồng hồ xoay, dịch bản đồ. Tuyến xanh, mũi tên và số mét vẫn lấy từ Google. Dữ liệu bản đồ © OpenStreetMap contributors.")
                                .font(.footnote).foregroundStyle(.secondary)
                            LabeledContent("Đường đã có", value: "\(model.osmWays)")
                            if let f = model.osmFit { LabeledContent("Tải bản đồ", value: f) }
                        } else {
                            Toggle("Bản đồ chi tiết", isOn: $model.osmRoads)
                        }
                        }
                        Picker("Thu phóng bản đồ đồng hồ", selection: $model.mapScale) {
                            Text("Tự động").tag(0)
                            Text("Sát (60 m)").tag(60)
                            Text("Rất gần (100 m)").tag(100)
                            Text("Gần (300 m)").tag(300)
                            Text("Vừa (500 m)").tag(500)
                        }
                        if model.mapScale == 0 {
                            Text("Còn xa chỗ rẽ thì bản đồ thu nhỏ (300 m; 500 m khi chạy trên 60 km/h), càng gần càng phóng to (tới 60 m khi còn dưới 50 m).")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Toggle("Google Maps đang để hướng Bắc", isOn: $model.googleNorthUp)
                        Text("Bật khi trong Google Maps đã bật Cài đặt › Điều hướng › Giữ bản đồ hướng Bắc. Đồng hồ vẫn xoay bản đồ theo hướng xe chạy. Phải giống cài đặt của Google.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Toggle("Hình nút giao khi gần chỗ rẽ", isOn: $model.junctionView)
                        Text("Dưới 150 m đồng hồ vẽ riêng ngã rẽ, nhánh phải vào tô xanh. Cần bản đồ Apple/OSM quanh xe (iPhone tự tải).")
                            .font(.footnote).foregroundStyle(.secondary)
                        if model.mapStyle == "roads" && model.osmRoads {
                            Picker("Nguồn vẽ bản đồ", selection: $model.mapSource) {
                                Text("Apple Maps").tag("apple")
                                Text("OpenStreetMap").tag("osm")
                            }
                            Text(model.mapSource == "apple"
                                 ? "iPhone tự vẽ bản đồ Apple quanh vị trí (khoảng 3,6 km), tách các đường rồi khớp với bản đồ Google. Google vẫn chỉ đường."
                                 : "Tải các đường quanh vị trí từ OpenStreetMap (miễn phí, cần mạng) rồi khớp với bản đồ Google. Dữ liệu bản đồ © OpenStreetMap contributors.")
                                .font(.footnote).foregroundStyle(.secondary)
                            LabeledContent("Đường đã tải", value: "\(model.osmWays)")
                            if let f = model.osmFit { LabeledContent("Khớp với Google", value: f) }
                        }
                    }
                }
                Section("Dẫn đường") {
                    Picker("Phương tiện (Apple Maps)", selection: $model.modeRaw) {
                        ForEach(MapKitProvider.Mode.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    Stepper("Báo trước: \(model.preM) m", value: $model.preM, in: 50...500, step: 50)
                    Stepper("Báo rẽ ngay: \(model.nowM) m", value: $model.nowM, in: 10...100, step: 10)
                    Toggle("Chữ hướng dẫn tiếng Việt trên đồng hồ", isOn: $model.guideOn)
                    if model.guideOn && !model.guideShown.isEmpty {
                        LabeledContent("Đang hiện", value: model.guideShown)
                    }
                    Text("Nguồn đường: Apple Maps (miễn phí). Apple không có chế độ xe máy; chế độ Xe máy dùng đường ô tô và tránh cao tốc.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Rung, tiếng và màn hình") {
                    Toggle("Rung khi sắp rẽ", isOn: $model.vibrate)
                    Toggle("Tiếng bíp trên đồng hồ khi sắp rẽ", isOn: $model.watchSound)
                    Toggle("Giữ màn hình iPhone luôn sáng khi dẫn đường", isOn: $model.keepAwake)
                }
                Section {
                    switch model.watch.state {
                    case .ready:
                        LabeledContent("Trạng thái", value: "Đã kết nối")
                        LabeledContent("Tin đã gửi", value: "\(model.watch.sent)")
                        if model.mapStyle == "screen" {
                            LabeledContent("Ảnh Google đã gửi", value: "\(model.watch.pictures)")
                        }
                        if let a = model.watch.lastAck {
                            LabeledContent("Đồng hồ rung", value: a.vibrateOn ? "bật" : "tắt")
                            LabeledContent("Đồng hồ đã rung", value: "\(a.played) lần")
                        }
                        Button("Ngắt kết nối", role: .destructive) { model.watch.disconnect() }
                    case .connecting:
                        ProgressView("Đang kết nối…")
                    case let .failed(msg):
                        Text(msg).foregroundStyle(.red)
                        if let at = model.watch.retryAt {
                            Text("Tự kết nối lại lúc \(at.formatted(date: .omitted, time: .standard))")
                                .foregroundStyle(.secondary)
                        }
                        Button("Thử lại ngay") { model.connectWatch() }
                    case .off:
                        Button("Kết nối đồng hồ") { model.connectWatch() }
                    }
                    Toggle("Tự kết nối đồng hồ khi mở app", isOn: $model.autoWatch)
                    NavInstallRow(watch: model.watch)
                } header: {
                    Text("Đồng hồ CMF Watch Pro 2")
                } footer: {
                    Text("Cần đồng hồ đã cài loader SDK và app Nav (nav-dyn). Khi mất kết nối, app tự kết nối lại (sau 2, 5, 10, 20 giây rồi mỗi 30 giây) cho tới khi bấm Ngắt kết nối; app iPhone vẫn dẫn đường được khi không có đồng hồ. Trước khi cài Nav, thoát Nav trên đồng hồ về mặt đồng hồ.")
                }
                Section("Thử nghiệm") {
                    if let f = model.lastFrame {
                        ShareLink(items: [f] + (model.lastFrameInfo.map { [$0] } ?? [])) { Label("Xuất khung hình Google đang đọc", systemImage: "square.and.arrow.up") }
                    }
                    Button("Tạo ảnh bản đồ Apple ở vị trí này") { model.exportAppleSnapshots() }
                    if let n = model.snapshotNote { Text(n).font(.footnote) }
                    if !model.appleSnapshots.isEmpty {
                        ShareLink(items: model.appleSnapshots) { Label("Chia sẻ ảnh", systemImage: "square.and.arrow.up") }
                    }
                }
                if let json = model.routeJSON {
                    Section("Gỡ lỗi") {
                        ShareLink(item: String(decoding: json, as: UTF8.self)) { Label("Xuất tuyến đường (JSON)", systemImage: "square.and.arrow.up") }
                    }
                }
            }
            .navigationTitle("Cài đặt")
            .toolbar { Button("Xong") { dismiss() } }
        }
    }
}

func km(_ m: Int) -> String {
    m >= 1000 ? String(format: "%.1f km", Double(m) / 1000) : "\(m) m"
}

func symbol(_ k: ManeuverKind) -> String {
    switch k {
    case .straight: "arrow.up"
    case .left: "arrow.turn.up.left"
    case .right: "arrow.turn.up.right"
    case .keepLeft: "arrow.up.left"
    case .keepRight: "arrow.up.right"
    case .sharpLeft: "arrow.down.left"
    case .sharpRight: "arrow.down.right"
    case .uturn: "arrow.uturn.down"
    case .roundabout: "arrow.triangle.turn.up.right.circle"
    case .arrive: "flag.checkered"
    case .slightLeft: "arrow.up.left"
    case .slightRight: "arrow.up.right"
    case .merge: "arrow.merge"
    case .rampLeft: "arrow.up.left"
    case .rampRight: "arrow.up.right"
    case .ferry: "ferry"
    case .destLeft, .destRight: "flag.checkered"
    }
}

/// Installs the nav-dyn bundled in this app onto the watch (no FMC Companion needed).
struct NavInstallRow: View {
    @ObservedObject var watch: WatchLink

    var body: some View {
        if let p = watch.installing {
            ProgressView("Đang cài Nav lên đồng hồ…", value: p)
        } else {
            Button {
                Task { await watch.installNav() }
            } label: {
                Label("Cài / cập nhật Nav lên đồng hồ\(WatchLink.bundledNav.map { " (bản \($0.version))" } ?? "")",
                      systemImage: "arrow.down.app")
            }
        }
        if let r = watch.installResult {
            Text(r).font(.footnote)
        }
    }
}
