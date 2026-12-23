# GODA-stats

Ứng dụng macOS native siêu nhẹ (~140 KB) viết bằng Swift, hiển thị nhanh các chỉ số **SSD**, **RAM** và **CPU** trực tiếp trên thanh Menu Bar.

## Tính năng
- **Siêu nhẹ, không làm nóng máy:** Dùng trực tiếp API hệ thống của macOS (`AppKit` + `Darwin/Mach`), tiêu tốn < 0.5% CPU, không vẽ biểu đồ GPU liên tục.
- **Tùy chọn hiển thị linh hoạt:** Bật/tắt tùy ý 1, 2 hoặc cả 3 chỉ số (`SSD`, `RAM`, `CPU`) ngay trong menu để không chiếm nhiều chỗ trên thanh Menu Bar.
- **Đo RAM chuẩn Activity Monitor:** Tính theo `App + Wired + Nén` (không cộng phần Cache có thể thu hồi của macOS), hiển thị thêm **áp lực RAM** (Xanh / Vàng / Đỏ) và **Swap**.
- **Tùy chỉnh tốc độ cập nhật:** `2 giây` / `3 giây` / `5 giây` (mặc định `3 giây`).
- **Khởi động cùng macOS:** Bật/tắt 1 chạm ngay trong menu.
- **Tự thích ứng giao diện Sáng / Tối** của macOS.

## Yêu cầu hệ thống
- macOS 13.0 trở lên (Apple Silicon & Intel)
- Xcode Command Line Tools (`xcode-select --install`) để tự biên dịch từ mã nguồn.

## Cài đặt nhanh (1 lệnh)

```bash
git clone https://github.com/phannhatgoda/GODA-stats.git
cd GODA-stats
chmod +x build.sh
./build.sh
open /Applications/GODA-stats.app
```

> Nếu chỉ muốn build ra thư mục `./build` mà chưa chép vào `/Applications`:
> ```bash
> ./build.sh --local
> ```

## Gỡ cài đặt

```bash
pkill -x GODA-stats 2>/dev/null || true
rm -rf /Applications/GODA-stats.app ~/Library/LaunchAgents/com.goda.stats.plist
```

## Giấy phép
MIT License © 2026 Phan Nhat (GODA)
