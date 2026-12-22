# StepX — Bản cài tại chỗ (On‑premise)

Cài StepX trên máy chủ của chính bạn. Toàn bộ chạy trong một máy; dữ liệu nằm lại trên máy đó.

## Yêu cầu
- Máy chủ Linux: Ubuntu 22.04 / 24.04 / 26.04 hoặc Debian 12 / 13, CPU x86‑64 hoặc ARM64, quyền `sudo`.
- Có internet để kích hoạt giấy phép, tải Kubernetes/các kho dữ liệu và nhận cập nhật.
- Chi tiết RAM/CPU/ổ đĩa và từng bước: xem `install_guide.html`.

## Cài đặt
1. Tải `install.sh` từ repo này (nút **Code → Download**, hoặc trang **Releases**).
2. Chạy:

   ```bash
   sudo bash install.sh
   ```

   `install.sh` tự tải đúng kit theo CPU của máy từ bản phát hành mới nhất, kiểm SHA‑256 rồi cài.
   Muốn kiểm trước mà không đổi gì trên máy: `sudo bash install.sh --check`.

### Cài ngoại tuyến (tuỳ chọn)
Tải sẵn kit đúng CPU từ trang **Releases** vào cùng thư mục với `install.sh`:
- `uname -m` ra `x86_64` → `stepx-<bản>-amd64.tar`
- `uname -m` ra `aarch64` → `stepx-<bản>-arm64.tar`

rồi chạy `sudo bash install.sh` (nó dùng kit bên cạnh thay vì tải về).

## Giấy phép
Khoá kích hoạt do StepX cấp. Chưa kích hoạt thì bản cài không chạy phần AI.

## Cập nhật
Trong portal: nút **Cập nhật**. Cách cập nhật bằng dòng lệnh và khi không vào được portal: xem `install_guide.html`.

## An toàn
- `install.sh` ghim sẵn SHA‑256 của kit và từ chối mọi kit khác — nên `install.sh` là tệp duy nhất bạn cần lấy đúng từ đây.
- Manifest trong kit được ký Ed25519; máy đã cài kiểm chữ ký trước mỗi lần cập nhật.
- Kit **không** chứa mã nguồn, source map, hay khoá bí mật của StepX.
