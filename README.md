# GODA.KiT

Bộ tiện ích **5-trong-1** cho macOS viết hoàn toàn bằng Swift native, siêu nhẹ trên thanh Menu Bar — gộp gọn **Theo dõi SSD/RAM/CPU**, **Chụp màn hình & ghi chú**, **Giữ máy luôn thức**, **Bộ gõ Tiếng Việt (Telex/VNI)** và **Lịch sử Clipboard**.

## Tính năng nổi bật

1. **Theo dõi hệ thống (`SSD | RAM | CPU`):**
   - Đo RAM theo đúng chuẩn **Activity Monitor** (`App + Wired + Nén`, không cộng Cache ảo), hiển thị thêm áp lực RAM (Xanh / Vàng / Đỏ) và Swap.
   - Tùy chọn bật/tắt linh hoạt **1, 2 hoặc cả 3 chỉ số** và **icon Giữ máy thức** trên thanh Menu Bar.
   - Tốc độ cập nhật `2s / 3s / 5s` (mặc định `3s`), tiêu tốn < 0.5% CPU, không vẽ biểu đồ GPU liên tục.

2. **Chụp màn hình & vẽ ghi chú nhanh (kiểu Lightshot):**
   - Chụp bằng **chạm 2 ngón tay (chuột phải)** vào icon Chụp màn hình trên thanh Menu Bar, hoặc phím tắt toàn cục (mặc định **`⇧⌘9`**, đổi được sang `⇧⌘2`, `⌥⌘S`, `⌃⇧4` hoặc tắt), hoặc bấm dòng đầu tiên **Chụp màn hình** trong menu.
   - Kéo chọn vùng chụp (hiển thị kích thước `WxH`, 8 điểm chỉnh vùng chọn).
   - Công cụ vẽ trực tiếp: **Bút vẽ (`1`)**, **Đường thẳng (`2`)**, **Mũi tên (`3`)**, **Hình tròn (`4`)**, **Hình chữ nhật (`5`)**, **Dạ quang (`6`)**, **Ghi chú chữ (`7`)**, **Đổi màu (`C`)**, **Hoàn tác (`⌘Z`)**.
   - **`⌘C` / `Enter`** để copy vào clipboard, **`⌘S`** để lưu PNG, **`Esc`** để hủy. Không chiếm RAM/CPU khi không chụp.

3. **Giữ máy luôn thức (kiểu Amphetamine):**
   - Dùng trực tiếp `IOKit` của macOS (`0% CPU`, `0 MB RAM`).
   - Icon đặt ở **đầu bên phải** (tách biệt hẳn với icon Chụp màn hình ở đầu bên trái). **Chạm 2 ngón tay (chuột phải)** vào icon để bật/tắt ngay:
     - Icon **nằm ngang** = Chế độ ngủ bình thường (TẮT).
     - Icon **dựng dọc** = Luôn thức, không tắt màn hình (BẬT).

4. **Bộ gõ Tiếng Việt (`Telex` & `VNI`) + Lịch sử Clipboard:**
   - Menu con cài đặt đầy đủ: **Kiểu gõ (`Telex` / `VNI`)**, **Kiểu bỏ dấu (`Mới` / `Cũ`)**, **Tắt bộ gõ riêng theo từng ứng dụng**, **Gõ tắt tùy chỉnh** (`ko → không`, `dc → được`..., chỉnh sửa trực tiếp qua file `macros.txt`), và **Lịch sử Clipboard** (15 mục gần nhất, 0% CPU thêm).
   - **Tự động sửa lỗi thông minh (kiểu Laban):** tự động nâng `ưo → ươ` (`dduwjoc → được`, `nguwfoi → người`), tự khôi phục từ tiếng Anh khi gõ nhầm dấu (`lâban → laban`, `gôgle → google`, `sẻver → server`), sửa mượt `choxo → chỗ`, `tooi → tôi`, xóa `Backspace` không kẹt chữ.
   - Tự động khôi phục kết nối nếu macOS tạm ngắt event tap. Đổi nhanh **`V ↔ E`** bằng **`⌥Z`** hoặc chạm 2 ngón vào ký hiệu `V`/`E`.

## Cài đặt nhanh

### Cách 1: Tải sẵn file cài đặt (không cần Xcode / Terminal)
1. Tải file **`GODA.KiT.zip`** mới nhất tại: [GitHub Releases](https://github.com/phannhatgoda/GODA.KiT/releases/latest)
2. Giải nén và kéo **`GODA.KiT.app`** vào thư mục **Applications** rồi mở.
3. Khi có bản mới, app sẽ tự báo cập nhật (hoặc bấm **Kiểm tra cập nhật...** trong menu) để tải và cập nhật chỉ với 1 bấm!

### Cách 2: Tự biên dịch từ mã nguồn (1 lệnh)

```bash
git clone https://github.com/phannhatgoda/GODA.KiT.git
cd GODA.KiT
chmod +x build.sh
./build.sh
open /Applications/GODA.KiT.app
```

> Phát hành phiên bản mới lên GitHub Releases (dành cho tác giả):
> ```bash
> chmod +x release.sh
> ./release.sh 1.8.9 "Mô tả những điểm mới"
> ```

## Gỡ cài đặt

```bash
pkill -x GODA.KiT 2>/dev/null || true
rm -rf /Applications/GODA.KiT.app ~/Library/LaunchAgents/com.goda.kit.plist
```

## Tác giả & Giấy phép
Phan Nhat (GODA.MEDIA) • www.goda.media • 088 8386 629  
MIT License © 2026
