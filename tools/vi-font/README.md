# Phông tiếng Việt cho thông báo trên đồng hồ (CMF Watch Pro 2)

Phông thông báo của đồng hồ là `/NAND:C/sans32.font` (phân vùng `fonts.bin`): phông LVGL nhị phân, Inter Medium 32 px,
2 bit/điểm, nén RLE. Nó có ă â đ ê ô ơ ư và các chữ có một dấu (á à ã…), nhưng thiếu cả khối U+1EA0–U+1EF9
(ả ạ ẻ ẹ ể ệ ụ ừ ữ ỹ…), nên những chữ đó hiện thành ô vuông.

`build_font.py` thêm 90 chữ đó, vẽ từ Inter Medium 32 px bằng FreeType (khớp với các chữ gốc: 27/29 khung chữ trùng,
sai khác điểm ảnh trung bình 0,03 mức), bước tiến lấy từ chữ gốc (a, â, ơ…). Chữ cũ giữ nguyên từng byte.
`lvf.py` đọc/ghi định dạng: giải mã lại cả 36.021 chữ gốc đúng y hệt, mã hoá lại cho ra cùng dòng bit giải mã.

```
pip install freetype-py pillow
python build_font.py sans32.font sans32_vi.font Inter-Medium.otf
python preview.py sans32_vi.font preview.png "Đã tiếp nhận nhiệm vụ"
```

Firmware: lấy bản FMC `1.0.0.73-wp2.17` (fmc.tools), thay tệp trong phân vùng bằng fwkit của
[cmf-watch-utils](https://github.com/fmctools/cmf-watch-utils) (`tooling`):

```
python -m fwkit.cli edit-sdfs fw-wp2.17.bin fonts.bin sans32.font sans32_vi.font fw-wp2.17-vi.bin
python -m fwkit.cli verify fw-wp2.17-vi.bin
```

Chỉ `fonts.bin` (và ota.xml/đầu tệp) khác; app, tài nguyên khác và AGPS giữ nguyên.

Kiểm trên QEMU (cmf-watch-utils `emu`): dựng NAND ảo với tài nguyên của bản đã vá, chạy `emu run --headless
--gdb-port 47123`, rồi `gdb-multiarch -batch -x qemu_show_text.gdb` (cần `dummy.elf` từ `make_dummy_elf.py` và
`text.bin`). Firmware gốc tự mở phông đã vá và vẽ đủ chữ tiếng Việt.
