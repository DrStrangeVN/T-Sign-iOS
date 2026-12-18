# T-Sign v2.3.0 — Pro On-Device iOS IPA Signer, Semi-Local OTA & Self-Updater

**T-Sign** là ứng dụng ký và cài đặt ứng dụng iOS trực tiếp trên thiết bị (on-device IPA signer & multi-source app store), kết hợp các công nghệ ký IPA và OTA tiên tiến nhất từ **LCSign 1.5**, **Feather**, **KSign**, **ESign** và **AltStore/SideStore** trên nền giao diện **Apple Inset-Grouped & Borderless Porcelain/Midnight** chuẩn iOS 17+ / iOS 26 Liquid Glass.

---

## Tính năng mới ở v2.3.0 (Vá Tận Gốc Lỗi Cài IPA, Mach-O Patcher & Hiệu Năng Toàn Diện)

### 1. Vendored Patched `Zsign` (`Packages/Zsign`) — Vá Tận Gốc Lỗi Ký & Cài IPA
- **Vá lỗi mất `embedded.mobileprovision` khi ký**: khắc phục lỗi mâu thuẫn hai chiều trong `claration/zsign@c4ba9da` (khiến `embedded.mobileprovision` bị bỏ qua hoặc xóa sai khi `removeProvision == false`) và vá crash do `completionHandler == nil`.
- **Kiểm tra bất biến hậu ký (Post-Sign Invariant)**: xác nhận ngay sau khi ký rằng `embedded.mobileprovision` tồn tại trong `.app` và đã được băm hợp lệ bên trong `_CodeSignature/CodeResources`, đồng thời mở rộng `application-identifier` tường minh cho cả ứng dụng chính lẫn các `PlugIns/*.appex`.

### 2. Semi-Local HTTP OTA (Mặc Định) & Local HTTPS CA Chain
- **Semi-Local HTTP OTA mặc định (chuẩn Feather / KSign)**: tạo `manifest.plist` qua HTTPS relay (`api.palera.in/genPlist`) và stream `.ipa` trực tiếp từ máy chủ HTTP cục bộ tốc độ tối đa — loại bỏ hoàn toàn lỗi hết hạn chứng chỉ TLS loopback (`backloop.dev`).
- **Chuẩn hoá giao thức OTA**: hỗ trợ đầy đủ HTTP `HEAD`, `Range` (`206 Partial Content` / `416 Range Not Satisfiable`), URL encoding nghiêm ngặt, mở cài đặt mượt qua **`SFSafariViewController` nội bộ** và hiển thị **Live Trace Log** theo thời gian thực.
- **Vá triệt để Local HTTPS OTA**: tự động loại bỏ tiền tố wildcard `*.` trên hostname loopback (`sanitizeLoopbackDomain`), giữ nguyên chuỗi **Intermediate CA** khi tạo PKCS#12 (`convertPEMToPKCS12`), cảnh báo hết hạn chứng chỉ TLS và hỗ trợ làm mới/nhập `.p12` tuỳ chỉnh.

### 3. `MachOPatcher` Thuần Swift (iOS 26+ & Keychain Fix)
- **Fixup slice `arm64e` (Chống crash iOS 26+)**: tự động vá cờ `CPU_SUBTYPE_LIB64` trên binary FAT32 / FAT64 / thin `arm64e` để tránh lỗi `dyld` khi chạy ứng dụng cũ trên iOS 26+.
- **Liquid Glass Control (`SDK 26 Patch` & `Compat Mode`)**: hỗ trợ bật ép Liquid Glass bằng cách nâng trường SDK trong `LC_BUILD_VERSION` lên `26.0`, hoặc tắt tương thích qua `UIDesignRequiresCompatibility`.
- **Entitlements Merging**: trích xuất trực tiếp entitlements nhúng sẵn trong binary và hợp nhất an toàn với `.mobileprovision` để giữ `Keychain Access Groups` và các quyền nhạy cảm.

### 4. Chế Độ Chỉ Sửa IPA (Modify-Only), Tweak `.bundle`/`.appex` & Bulk Install
- **Chế độ `Chỉ sửa IPA (Không ký)` (`Modify-Only`)**: chỉnh sửa `Info.plist`, Icon, PlugIns, Tweak và đóng gói lại `.ipa` vào mục **Chưa ký** mà không chạy ký chữ ký mã và không tự bật hộp thoại cài OTA.
- **Đồng bộ sâu PlugIns & `.lproj`**: tự cập nhật Bundle ID đồng bộ cho `PlugIns/*.appex` và sửa tên hiển thị trong các tệp ngôn ngữ `.lproj/InfoPlist.strings`.
- **Tiêm Tweak mở rộng**: hỗ trợ `.dylib`, `.deb` (giải nén an toàn GNU `@LongLink` & chống path traversal), `.framework` và `.bundle`; hỗ trợ tiêm vào `PlugIns/*.appex` và tự động viết lại đường dẫn `@rpath` của `CydiaSubstrate` trên cả binary chính lẫn tweak.
- **Bulk Install Queue (`BulkInstallSheet`)**: chọn nhiều IPA đã ký trong Thư viện để cài đặt lần lượt qua hàng đợi OTA.

### 5. Self-OTA Auto-Updater Chuẩn Bảo Mật (SHA-256 + 3 Chiến Lược)
- Tải bản phát hành bằng `URLSessionDownloadDelegate` streaming trực tiếp xuống đĩa (không chiếm RAM), **kiểm tra toàn vẹn SHA-256** theo `app-repo.json`, và hỗ trợ **3 chiến lược cập nhật**:
  1. **Cập nhật đè qua OTA** (giữ nguyên dữ liệu & Bundle ID)
  2. **Cài song song** (đổi Bundle ID mới để chạy bản thử nghiệm song song)
  3. **Tải & Chia sẻ IPA** (xuất thẳng cho TrollStore / công cụ cài ngoài)

### 6. Kiến Trúc Hiệu Năng Không Chặn UI
- **`AppIconCache` & `QRCodeGenerator`**: giải mã ảnh icon ở background bằng `preparingForDisplay()`, cache hai tầng (`NSCache` + `URLCache` 180MB) và dùng chung `CIContext` cho mã QR.
- **Nhập tệp & gói chứng chỉ hoàn toàn Off-Main**: `importIPAAsync` và `importCertificatePackAsync` quét trước central directory của ZIP (`ZIPFoundation.Archive`), giải nén chọn lọc và xác thực OpenSSL `.p12` ngoài Main Thread — loại bỏ giật khung hình khi chọn file `.zip`/`.ipa` dung lượng lớn.
- **Streaming `WiFiUploaderServer` & `BackgroundKeepAlive`**: ghi luồng upload thẳng xuống tệp tạm theo chunk, không giữ hàng trăm MB trong bộ nhớ; đồng bộ nguồn tiến triển (progressive multi-source sync) và giữ tiến trình nền sạch ngoài Main Thread.

---

## Các Nền Tảng Đã Hoàn Thiện Từ v2.0 → v2.2

- **Native iOS Share Extension (`TSignShareExtension.appex`) & Open-In chuẩn iOS**: xuất hiện trong Share Sheet của Files, Telegram, Zalo, Safari; truyền tệp qua cầu nối HTTP `127.0.0.1` (`ShareLoopbackHTTPServer`) không cần App Group Entitlement; cấu hình `LSSupportsOpeningDocumentsInPlace = false`, `LSHandlerRank = Default` và UTI `.tipa`.
- **Luồng "Ký & Cài luôn" 1 chạm (`QuickInstallSheet`)**: nhận tệp → ký tự động → bật OTA → mở hộp thoại cài đặt iOS ngay lập tức.
- **OpenSSL 3.x PBES2 `.p12` Fix & Smart `pass.txt`**: hỗ trợ cả PBES2/AES-256-CBC/SHA-256 lẫn RC2/3DES (`default` + `legacy` provider), tự đọc mật khẩu `Password: ...` / `Mật khẩu: ...`, kèm kiểm tra khớp giữa `.p12` và `.mobileprovision` + kiểm tra thu hồi Apple OCSP.
- **Giao diện 5 Tab chuẩn iOS (`Thư viện` · `Kho nguồn` · `Tệp` · `Chứng chỉ` · `Cài đặt`)**: sử dụng `UIDocumentPickerViewController` nguyên bản (`TSignDocumentPicker`), `.searchable` gốc, 4 chế độ màu (`Porcelain` · `Midnight` · `Pure OLED` · `Hệ thống`), bộ 4 App Icon Kính Mờ 3D (`Ocean` · `Dark` · `Porcelain` · `Cyan`), song ngữ Việt/Anh và khóa Face ID.
- **Kho Nguồn 17+ Repo Chuẩn + Web IPA Sniffer + File Manager Pro**: tự phát hiện cập nhật app đã cài (`SemVer`), trình duyệt bắt link `.ipa`/`.deb`/`.zip`, tải đa luồng `TurboDownloadManager`, chỉnh sửa Plist XML/Binary, Hex Viewer và xem log trực tiếp.

---

## So Sánh Tính Năng (v2.3.0)

| Tính năng | LCSign | Feather | KSign | **T-Sign v2.3.0** |
|---|:---:|:---:|:---:|:---:|
| Vendored Patched Zsign (`embedded.mobileprovision` + Invariant Check) | ✓ | ✓ | ✓ | **✓ (Đã vá tận gốc)** |
| Semi-Local HTTP OTA (Mặc định) + Local HTTPS CA Chain + HEAD/Range | Giới hạn | ✓ | ✓ | **✓ (Cả 2 chế độ)** |
| Mach-O `arm64e` Fixup + SDK 26 Liquid Glass + Entitlements Merging | — | Một phần | Một phần | **✓ (Thuần Swift)** |
| Chế độ `Modify-Only` + Đồng bộ PlugIns/`.lproj` + `.bundle`/`.appex` Tweak | Một phần | Một phần | Giới hạn | **✓ (Đầy đủ)** |
| Native Share Extension (`127.0.0.1` Bridge) + 1-Tap Quick Install | ✓ | — | — | **✓** |
| Bulk Install Queue + Batch Signing | Giới hạn | — | Giới hạn | **✓** |
| Self-OTA Auto-Updater (SHA-256 + 3 Chiến lược) | — | — | — | **✓** |
| 17+ Repo Sources + Installed App Update Matcher + Web IPA Sniffer | Một phần | ✓ | ✓ | **✓ (Hợp nhất)** |
| Async Off-Main `.zip`/`.ksign` Cert Pack + OpenSSL 3 PBES2 + OCSP | ✓ | ✓ | ✓ | **✓ (Off-Main)** |
| File Manager Pro (Binary/XML Plist Editor + Hex Viewer + ZIP/DEB) | ✓ | — | — | **✓** |
| Off-Main `AppIconCache` + Streaming Wi-Fi Uploader | — | Một phần | — | **✓** |

---

## Cài Đặt Bản `.ipa` Lên iPhone / iPad

Tải file `T-Sign-2.3.0.ipa` từ mục [Releases](../../releases/tag/v2.3.0) hoặc thêm repo chính thức vào T-Sign / AltStore / Feather:
`https://raw.githubusercontent.com/DrStrangeVN/T-Sign-iOS/main/app-repo.json`

1. **TrollStore** (Khuyên dùng nếu thiết bị hỗ trợ): mở `T-Sign-2.3.0.ipa` bằng TrollStore để cài đặt vĩnh viễn.
2. **Chứng chỉ Apple Developer (`.p12` + `.mobileprovision`)**: ký bằng Sideloadly, Feather, ESign hoặc dịch vụ ký trực tuyến.
3. **Apple ID miễn phí (7 ngày)**: cài qua **AltStore**, **SideStore** hoặc **Sideloadly** trên macOS/Windows.
4. **Cập nhật từ bản cũ**: vào tab **Cài đặt → Tự cập nhật OTA** để tải, kiểm tra SHA-256 và cài bản v2.3.0 ngay trên máy.

---

## Tự Build Từ Mã Nguồn (macOS + Xcode)

```bash
brew install xcodegen
git clone https://github.com/DrStrangeVN/T-Sign-iOS.git
cd T-Sign-iOS
make certs    # Tải chứng chỉ TLS loopback từ backloop.dev
make project  # Sinh T-Sign.xcodeproj bằng XcodeGen (dùng Packages/Zsign nội bộ)
make test     # Chạy 35+ unit test trên iOS Simulator
make ipa      # Đóng gói build/T-Sign-2.3.0.ipa (arm64 app + Share Extension)
```

---

## Giấy Phép & Ghi Nhận
- Xây dựng với vendored patched [Zsign](Packages/Zsign) (dựa trên [claration/zsign](https://github.com/claration/zsign)), [ZIPFoundation](https://github.com/weichsel/ZIPFoundation), [OpenSSL](https://github.com/krzyzanowskim/OpenSSL) và chứng chỉ loopback TLS từ [backloop.dev](https://backloop.dev).
