# nav-dyn (app đồng hồ)

Chép `nav-dyn/` vào `sdk/examples/` của cmf-watch-sdk (commit fcee9c65, thêm vào members của sdk/Cargo.toml) và build như các ví dụ khác
(`cargo build --release -p nav-dyn`, rồi pack bằng `wp2apps`). Đã chạy đạt trên trình giả lập SDK (8/8 ACK, 6/6 khung hình).
Chưa cài lên đồng hồ thật.

v13 (app 1.0): bản đồ vector do đồng hồ tự vẽ (contract v0.5: TILE 0x0D, POSE 0x0E, ROUTE 0x0F, đồng hồ trả TILES_HELD 0x82).
Thử trên trình giả lập: `python3 tools/reference/sim_vector.py /tmp/v13.script` rồi
`scripts/sim nav-dyn --headless --script /tmp/v13.script --frames /tmp/v13`. Gói: `scripts/build-app nav-dyn 13`.
