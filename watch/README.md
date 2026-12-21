# nav-dyn (app đồng hồ)

Chép `nav-dyn/` vào `sdk/examples/` của cmf-watch-sdk (commit fcee9c65, thêm vào members của sdk/Cargo.toml) và build như các ví dụ khác
(`cargo build --release -p nav-dyn`, rồi pack bằng `wp2apps`). Đã chạy đạt trên trình giả lập SDK (8/8 ACK, 6/6 khung hình).
Chưa cài lên đồng hồ thật.

v16 (app 1.2.1): màn hình mũi tên khi có dòng chữ tiếng Việt thì bỏ nhãn tiếng Anh và tên phố bên dưới; không có số mét
(Google không hiện mét ở bước "về phía ...") thì mũi tên to ở giữa. Gói: `scripts/build-app nav-dyn 16` (114285 B, sha256 43c5e9ae…fe70).

v15 (app 1.2): khi gần (thang ≤ 300 m) đường vẽ thành dải có viền: vẽ viền của mọi đường trước rồi mới tô ruột,
nên chỗ giao nhau liền mạch; to nhỏ theo cấp (đường lớn cam, phố xám sáng, ngõ xám), tuyến cyan có viền đen ở trên cùng.
Gói: `scripts/build-app nav-dyn 15` (114189 B, sha256 0bda4d56…e8dd). Dải rộng dùng bút tròn (mép đường chéo không bị bậc thang).
Biểu tượng rẽ theo bộ của Google (contract v0.7, kind 0..17): thẳng, trái/phải, chếch, gấp, quay đầu, vòng xuyến
có số lối ra, giữ làn/ngã ba, nhập làn, lối rẽ (ramp), phà, điểm đến bên trái/phải; vẽ bằng `turn_icon`.

v14 (app 1.1): dòng chỉ dẫn tiếng Việt ở trên cùng (contract v0.6: GUIDE 0x10, UTF-8 ≤ 120 byte), vẽ bằng phông riêng
của app (Inter SemiBold 22 px, 2 bit/điểm, `src/vi_font.rs` tạo bởi `tools/font/make_vi_font.py`; xem trước bằng
`tools/font/preview_vi_font.py`) vì phông firmware thiếu ể ậ ụ… Tối đa 2 dòng, ngắt theo từ, thừa thì "…".
Gói: `scripts/build-app nav-dyn 14` (111 393 B, sha256 41d30703…759d).

v13 (app 1.0): bản đồ vector do đồng hồ tự vẽ (contract v0.5: TILE 0x0D, POSE 0x0E, ROUTE 0x0F, đồng hồ trả TILES_HELD 0x82).
Thử trên trình giả lập: `python3 tools/reference/sim_vector.py /tmp/v13.script` rồi
`scripts/sim nav-dyn --headless --script /tmp/v13.script --frames /tmp/v13`. Gói: `scripts/build-app nav-dyn 13`.
