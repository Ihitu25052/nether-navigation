# Nether Navigation

App dẫn đường tự làm cho **CMF Watch Pro 2**, không phụ thuộc G Navigation.

- `ios/` app iPhone (SwiftUI). Nguồn đường hiện tại: **Apple MapKit** (miễn phí, không cần khóa API).
  - `ios/NavCore`: hợp đồng dữ liệu v0 + engine dẫn đường (bản Swift của `tools/reference`), có test so khớp với bản Python.
  - `ios/NavCore/Sources/WatchWire`: kết nối đồng hồ (ABI 1.4 K-session), lấy từ fmctools/companion WireKit (MIT, xem `LICENSES/`).
- `watch/nav-dyn`: app đồng hồ (Rust, cmf-watch-sdk): mũi tên rẽ, khoảng cách, mini map, rung, cảnh báo NO DATA.
- `tools/reference`: bản tham chiếu Python (engine, hợp đồng, dữ liệu thử) và `make_golden.py`.

## Lấy file IPA (GitHub Actions)

Mỗi lần đẩy code lên `main`, workflow **iOS IPA (unsigned)** build file `.ipa` chưa ký trên máy macOS của GitHub.

```
gh run list --workflow ios.yml --limit 3
gh run download --name NetherNav-unsigned-ipa
```

Sau đó ký và cài bằng Apple ID miễn phí (Sideloadly, AltStore…); bản ký miễn phí hết hạn sau 7 ngày, cài lại là được.

## Gửi điểm đến từ Google Maps

1. Trong app Phím tắt (Shortcuts), tạo phím tắt mới, bật **Hiển thị trong Bảng chia sẻ**, nhận *URL và Văn bản*.
2. Thêm hành động **Mã hóa URL** (URL Encode) cho *Đầu vào phím tắt*.
3. Thêm **Mở URL**: `nethernav://go?text=` + kết quả mã hóa (thêm `&start=1` để bắt đầu dẫn đường ngay).
4. Trong Google Maps: chọn địa điểm → Chia sẻ → chọn phím tắt đó.

Cũng có thể sao chép link Google Maps rồi bấm nút **Dán** trong app.

## Giới hạn hiện tại

- Apple Maps không có chế độ xe máy: chế độ *Xe máy* dùng đường ô tô và tránh cao tốc. Dữ liệu Apple ở Việt Nam còn hạn chế.
- Kết nối đồng hồ thật cần loader SDK trên đồng hồ (chưa làm, gate G09). Không có đồng hồ thì app iPhone vẫn tự dẫn đường và rung trên iPhone.
- Nguồn "đọc màn hình Google Maps": bản tham chiếu `tools/reference/gscreen.py` đã đọc được băng chỉ dẫn, mũi tên (thẳng/trái/phải), ô "Sau đó", vị trí và đường đi (mini map) từ ảnh chụp; chữ sẽ do Apple Vision đọc trên iPhone. Chưa đưa vào app.
