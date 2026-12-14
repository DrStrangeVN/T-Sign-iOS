# T-Sign — All-in-One iOS IPA Signer & Multi-Source Store

T-Sign là ứng dụng ký và cài đặt ứng dụng iOS trực tiếp trên thiết bị (on-device IPA signer & multi-source app store), tổng hợp kiến trúc lõi từ **LCSign**, **Feather**, **KSign**, **ESign** và **SideStore** trên nền giao diện **Cupertino Borderless Porcelain & Midnight** tối giản, hỗ trợ iOS 17+ và Liquid Glass trên iOS 26.

---

## Tính năng nổi bật

### 1. Kho Nguồn Đa Định Dạng & Tải Tốc Độ Cao
- **12 nguồn chuẩn cài sẵn** đã kiểm chứng hoạt động (AltStore Official, SideStore Official, SideStore Community Picks, Feather, KSign, UTM, Provenance, RandomSource, Quantum Source, WuXu's Library, DriftyWinds, iSH).
- **Universal Source Importer**: hỗ trợ URL AltStore/Feather/KSign/Scarlet JSON, nhập hàng loạt nhiều link cùng lúc, giải mã chuỗi `source[...]` (Base64 & raw) của ESign, hoặc dán trực tiếp nội dung JSON.
- **Lịch sử phiên bản**: xem và chọn tải phiên bản cũ hơn trực tiếp từ trang chi tiết ứng dụng.
- **Turbo Download Manager**: tải song song nhiều kết nối, hiển thị tốc độ MB/s thời gian thực, hỗ trợ Tạm dừng / Tiếp tục / Huỷ, kiểm tra SHA-256 và tuỳ chọn **Tải & Ký ngay 1 chạm**.

### 2. Phòng Ký Zsign + OpenSSL & Tuỳ Biến Chuyên Sâu
- **Ký chứng chỉ `.p12` + `.mobileprovision`** hoặc **Ad-Hoc Sign** (cho TrollStore / AppSync) ngay trên iPhone/iPad.
- **Ký hàng loạt (Batch Signing)**: chọn nhiều IPA và ký liên tiếp với cấu hình chung.
- **Tuỳ chỉnh Bundle & Info.plist**: đổi Tên hiển thị, Bundle ID (+ nút **PPQ** thêm hậu tố ngẫu nhiên tránh xung đột), Phiên bản, Min iOS, thay Icon ứng dụng trực tiếp từ Ảnh.
- **Power Toggles**: bật `UIFileSharingEnabled` (Files App), hỗ trợ đa nhiệm iPad, gỡ `UISupportedDevices`, gỡ Apple Watch app, gỡ PlugIns/Extensions, bật 120Hz ProMotion (`CADisableMinimumFrameDurationOnPhone`), xoá `embedded.mobileprovision` sau khi ký.
- **Tweak Injection & Mach-O Inspector**:
  - Giải nén `.deb` (Debian AR + GZIP/LZMA + TAR) thuần Swift để lấy `.dylib` / `.framework`.
  - Nhúng weak/strong dylib qua `Zsign.injectDyLib`, tự động sửa đường dẫn `CydiaSubstrate` sang `@rpath`, và gỡ các dylib không mong muốn khỏi Mach-O.

### 3. Máy Chủ Cài Đặt OTA HTTPS Cục Bộ & Wi-Fi Uploader
- **Local HTTPS OTA Server (`Network.framework` TLS + `backloop.dev`)**: phát `manifest.plist` và stream `.ipa` hỗ trợ HTTP `Range` + tiến trình % trực tiếp để cài bằng `itms-services://` không cần máy tính, kèm mã QR cài sang iPhone/iPad khác trong mạng LAN.
- **Background Audio Keep-Alive**: giữ tiến trình tải và stream OTA không bị iOS ngắt giữa chừng (có thể bật/tắt trong Cài đặt).
- **Wi-Fi Uploader**: bật web server kéo thả từ trình duyệt máy tính sang T-Sign qua địa chỉ LAN + QR Code.

### 4. Quản Lý Chứng Chỉ, Tệp & Bảo Mật
- Tự động phân tích `.mobileprovision` (Team Name/ID, ngày hết hạn, Wildcard, danh sách UDID có tìm kiếm, Entitlements) và kiểm tra **Apple OCSP** trực tiếp qua `Zsign.checkRevokage`.
- **File Manager & Plist Viewer**: duyệt cây thư mục, xem XML plist, tính SHA-256 & MD5, xuất sao lưu `.zip` toàn bộ chứng chỉ/tweak/nguồn.
- **4 chế độ giao diện tức thì**: `Sáng (Porcelain)` · `Tối (Midnight)` · `Đen (Pure OLED)` · `Hệ thống`, song ngữ **Tiếng Việt / English**, đổi 4 App Icon, khoá **Face ID**.

---

## So sánh nhanh với LCSign / Feather / KSign

| Tính năng | LCSign | Feather | KSign | **T-Sign** |
|---|:---:|:---:|:---:|:---:|
| Zsign + OpenSSL On-device Signing | ✓ | ✓ | ✓ | **✓** |
| Local TLS OTA (`backloop.dev`) + QR LAN | ✓ | ✓ | ✓ | **✓** |
| AltStore/Feather + ESign `source[...]` + JSON | Giới hạn | ✓ | ✓ | **✓ (Hợp nhất)** |
| Tweak Injection (`.dylib`, `.framework`, `.deb`) | ✓ | ✓ | ✓ | **✓** |
| Mach-O Dylib Inspector & Removal | ✓ | ✓ | ✓ | **✓** |
| Batch Signing (Ký hàng loạt) | ✓ | — | ✓ | **✓** |
| Wi-Fi Uploader + File/Plist/Hash Tools | ✓ | — | — | **✓** |
| 4-Mode Theme (Porcelain / Midnight / OLED) + VN | — | — | — | **✓** |

---

## Cài đặt bản `.ipa` lên iPhone / iPad

Tải file `T-Sign-1.0.0.ipa` từ mục [Releases](../../releases) và cài bằng một trong các cách sau:
1. **TrollStore** (Khuyên dùng nếu thiết bị hỗ trợ): mở `T-Sign-1.0.0.ipa` bằng TrollStore để cài đặt vĩnh viễn không cần gia hạn.
2. **Chứng chỉ Apple Developer (`.p12` + `.mobileprovision`)**: ký bằng Sideloadly, Feather, ESign hoặc dịch vụ ký trực tuyến.
3. **Apple ID miễn phí (7 ngày)**: cài qua **AltStore**, **SideStore** hoặc **Sideloadly** trên macOS/Windows.

---

## Tự build từ mã nguồn (macOS + Xcode)

```bash
brew install xcodegen
git clone https://github.com/DrStrangeVN/T-Sign-iOS.git
cd T-Sign-iOS
make certs    # Tải chứng chỉ TLS loopback từ backloop.dev
make project  # Sinh T-Sign.xcodeproj bằng XcodeGen
make test     # Chạy unit test trên iOS Simulator
make ipa      # Đóng gói build/T-Sign-1.0.0.ipa
```

---

## Giấy phép & Ghi nhận
- Xây dựng với [claration/zsign](https://github.com/claration/zsign), [ZIPFoundation](https://github.com/weichsel/ZIPFoundation), và chứng chỉ loopback TLS từ [backloop.dev](https://backloop.dev).
