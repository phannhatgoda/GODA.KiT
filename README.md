# GODA.mac

Bộ tiện ích **4-trong-1** cho macOS viết hoàn toàn bằng Swift native, siêu nhẹ trên thanh Menu Bar — thay thế cùng lúc **State** + **Lightshot** + **Amphetamine** + **Bộ gõ Tiếng Việt (Telex)**.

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

4. **Bộ gõ Tiếng Việt (GODA-Telex):**
   - Tích hợp sẵn ngay trong menu (tắt mặc định để không xung đột nếu bạn đang chạy bộ gõ khác; bật lên sẽ hiện ký hiệu `V`/`E` nhỏ gọn trên thanh Menu Bar).
   - Hỗ trợ đầy đủ Telex, bỏ dấu tự do, ghép dấu thông minh (gõ `choxo` -> `chỗ`, `tooi` -> `tôi`, xóa `Backspace` rồi gõ lại không bị kẹt chữ tiếng Anh).
   - Tự động khôi phục kết nối nếu macOS tạm ngắt event tap khi chạy tác vụ nặng.
   - Đổi nhanh **Tiếng Việt (V) ↔ Tiếng Anh (E)** bằng **`⌥Z`** hoặc chạm 2 ngón vào ký hiệu `V`/`E`.

## Cài đặt nhanh (1 lệnh)

```bash
git clone https://github.com/phannhatgoda/GODA.mac.git
cd GODA.mac
chmod +x build.sh
./build.sh
open /Applications/GODA.mac.app
```

> Nếu chỉ muốn build ra thư mục `./build`:
> ```bash
> ./build.sh --local
> ```

## Gỡ cài đặt

```bash
pkill -x GODA.mac 2>/dev/null || true
rm -rf /Applications/GODA.mac.app ~/Library/LaunchAgents/com.goda.mac.plist
```

## Giấy phép
MIT License © 2026 Phan Nhat (GODA)
