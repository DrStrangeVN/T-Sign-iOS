# T-Sign v2.2.0 — Pro On-Device iOS IPA Signer, Share Extension & Self-OTA Store

**T-Sign** là ứng dụng ký và cài đặt ứng dụng iOS trực tiếp trên thiết bị (on-device IPA signer & multi-source app store), tổng hợp toàn bộ tính năng mạnh nhất từ **LCSign 1.5**, **Feather**, **KSign**, **ESign** và **AltStore/SideStore** trên nền giao diện **Apple Inset-Grouped & Borderless Porcelain/Midnight** chuẩn iOS, hỗ trợ iOS 17+ và Liquid Glass trên iOS 26.

---

## Tính năng mới ở v2.2.0 (Share Extension & Cài Luôn 1 Chạm)

- **Native iOS Share Extension (`TSignShareExtension.appex`)**: xuất hiện trực tiếp trong **Share Sheet** của Files, Telegram, Zalo, Safari cho mọi `.ipa`, `.tipa`, `.zip`, `.ksign`, `.p12`, `.mobileprovision`, `.deb`, `.dylib` hoặc link tải `.ipa`/repo. Truyền tệp qua cầu nối HTTP `127.0.0.1` phân mảnh bộ nhớ thấp, không cần App Group Entitlement riêng.
- **Sửa triệt để Open-In / "Mở bằng T-Sign"**: cập nhật `LSSupportsOpeningDocumentsInPlace = false`, `LSHandlerRank = Default` và bổ sung UTI `.tipa` để iOS luôn hiện tùy chọn mở bằng T-Sign và tự sao chép tệp vào Sandbox an toàn.
- **Luồng "Ký & Cài luôn" 1 chạm (`QuickInstallSheet`)**: tự nhận file vừa chia sẻ hoặc tải link từ Share Sheet → tự ký bằng chứng chỉ đang chọn (hoặc Ad-Hoc nếu chưa có chứng chỉ) → bật `LocalOTAServer` HTTPS → **tự kích hoạt hộp thoại cài đặt iOS (`itms-services://`)** ngay khi sẵn sàng. Thêm nút **Cài luôn** ngay trên từng dòng trong Thư viện và tùy chọn bật/tắt trong Cài đặt.

## Tính năng ở v2.1.1 (P12 OpenSSL 3 Fix & 3D Frosted AppIcon)

- **Vá triệt để lỗi mã `-26275` khi nhập `.p12` / `.zip` mới**: bổ sung xác thực PKCS#12 trực tiếp bằng **OpenSSL 3.x** (`default` + `legacy` provider cùng hoạt động), hỗ trợ hoàn hảo cả file `.p12` dùng PBES2/AES-256-CBC/SHA-256 hiện đại lẫn RC2/3DES truyền thống.
- **Đọc mật khẩu `pass.txt` thông minh & Hiện/Ẩn mật khẩu**: tự tách mật khẩu từ các định dạng `Password: 1`, `Mật khẩu: ...`, `pw = "..."` bên trong gói `.zip`/`.ksign`, và thêm nút mắt hiện/ẩn mật khẩu trong `ImportCertSheet`.
- **Bộ 4 App Icon Kính Mờ 3D mới (Ocean · Dark · Porcelain · Cyan)**: thiết kế lại hoàn toàn theo phong cách thủy tinh mờ 3D đa lớp (chiếu sáng 315° với viền specular) hiển thị trực tiếp bản xem trước trong Cài đặt.

## Tính năng ở v2.1.0 (Hotfix Picker & 5-Tab Overhaul)

- **Sửa triệt để lỗi chọn chứng chỉ & file `.zip` trên iPhone/iPad thật**: thay thế `.fileImporter` của SwiftUI bằng `UIDocumentPickerViewController` nguyên bản (`TSignDocumentPicker`), bật `UISupportsDocumentBrowser` và khai báo đầy đủ `UTImportedTypeDeclarations` cho `.p12`, `.pfx`, `.mobileprovision`, `.zip`, `.ksign`, `.esigncert`, `.ipa`, `.tipa`, `.deb`, `.dylib`.
- **Nhập gói chứng chỉ thông minh**: tự lọc bỏ `__MACOSX`, thử danh sách mật khẩu phổ biến (`""`, `"1"`, `"123456"`, `"applep12.com"`, `"applep12"`) hoặc tự mở `ImportCertSheet` điền sẵn đường dẫn `.p12` + `.mobileprovision` để nhập mật khẩu tuỳ chỉnh, không bao giờ lỗi im lặng.
- **Tối ưu giao diện chuẩn LCSign 1.5**: tái cấu trúc thành **5 tab rõ ràng** (`Thư viện` · `Kho nguồn` · `Tệp` · `Chứng chỉ` · `Cài đặt`), dùng `NavigationStack` lớn + `.searchable` gốc của iOS, xoá bỏ các tiêu đề cồng kềnh và thanh tìm kiếm nổi chắn màn hình.

## Tính năng cốt lõi từ v2.0.0

### 1. Tự Cập Nhật Qua OTA Ngay Trong Ứng Dụng (Self-OTA Auto-Updater)
- Tự động kiểm tra bản phát hành mới từ **GitHub Releases API** (`DrStrangeVN/T-Sign-iOS`) và **`app-repo.json`**, kèm thông báo đẩy cục bộ (`UNUserNotificationCenter`) khi có phiên bản mới.
- **Cập nhật 1 chạm**: tải trực tiếp `T-Sign-x.y.z.ipa` với thanh tiến trình thời gian thực → tự ký (Ad-Hoc hoặc chứng chỉ `.p12`) giữ nguyên Bundle ID hiện tại → mở `LocalOTAServer` HTTPS & kích hoạt `itms-services://` cài đè ngay trên thiết bị, hỗ trợ **Bỏ qua phiên bản** hoặc **Tải IPA / Share**.

### 2. Kho Nguồn 17+ Repo Chuẩn & Tự Động Bắt Cập Nhật App Đã Cài
- **17 nguồn hợp lệ cài sẵn** đã kiểm chứng live (T-Sign Official, AltStore Official, SideStore Official, SideStore Community Picks, Feather Official, KSign Official, Quantum Source, Quantum Source++, swaggyP36000 IPA Library, WuXu's Complete Library, YTLitePlus Official, UTM, Provenance, OatmealDome DolphiniOS, DriftyWinds, RandomSource, iSH).
- **News Carousel & Lọc/Sắp xếp thông minh**: thanh tin tức từ nguồn, chip lọc theo danh mục, sắp xếp theo Tên / Ngày / Phiên bản, đánh dấu **Yêu thích** và **Quick Recommended Directory**.
- **Installed App Update Matcher**: đối chiếu các `.ipa` trong Thư viện với toàn bộ kho nguồn theo `SemVer`, tự gắn badge số lượng cập nhật lên tab Thư viện.
- **Universal Source Importer**: hỗ trợ JSON AltStore/Feather/KSign/Scarlet, nhập nhiều link cùng lúc, giải mã `source[...]` (Base64 & raw) của ESign, hoặc dán trực tiếp nội dung JSON.

### 3. Web IPA Sniffer Browser & Turbo Download Manager
- **Web IPA Sniffer (`WKWebView`)**: duyệt web trực tiếp trong app với bookmark nhanh, thanh tiến trình và bộ ngửi file tự động bắt các link `.ipa`, `.tipa`, `.deb`, `.dylib`, `.zip`, `.ksign`, `.p12`, `.mobileprovision` đẩy thẳng vào `TurboDownloadManager`.
- **Turbo Download Manager**: tải song song nhiều kết nối, hiển thị tốc độ MB/s thời gian thực, hỗ trợ Tạm dừng / Tiếp tục / Huỷ, kiểm tra SHA-256 và **Tải & Ký ngay 1 chạm**.

### 4. Phòng Ký Zsign 4 Tab Chuyên Sâu (`SigningStudioSheet`)
- **4 tab có tổ chức**: `Cơ bản` · `Info.plist` · `PlugIns & Dylib` · `Nâng cao`.
- **Clone App 1 chạm**: nhân bản ứng dụng với hậu tố Bundle ID riêng và huy hiệu số (`Signal Cyan`) đè trực tiếp lên App Icon.
- **Bảo vệ PPQ**: bật hậu tố chống trùng Bundle ID Apple Developer (`.ppq.<suffix>` tuỳ chỉnh hoặc ngẫu nhiên).
- **Info.plist & Tweak Injection**: trình chỉnh sửa Key-Value (`String`/`Bool`/`Int`), Custom URL Schemes, ép giao diện Light/Dark (`UIUserInterfaceStyle`), tương thích Liquid Glass (`UIDesignRequiresCompatibility`), Document Browser, ATS Arbitrary Loads, tắt/xoá từng `.appex` trong `PlugIns`, đổi dylib install path (`CydiaSubstrate` → `@rpath`), xuất framework nhúng ra Tweak Vault, kiểm tra kiến trúc Mach-O (`arm64` / FAT) và nhúng **Custom Entitlements XML**.
- **Nén IPA tuỳ chọn** (`Không nén` / `Nhanh` / `Mặc định` / `Tối đa`) và **Signing Defaults** cấu hình sẵn cho mọi lần ký.

### 5. Trình Quản Lý Chứng Chỉ & File Manager Pro
- **1-Tap Cert Pack Importer**: nhập trực tiếp gói chứng chỉ `.zip` / `.ksign` / `.esigncert` (hỗ trợ cả mở từ Files / Share Sheet), tự động tìm `.p12`, `.mobileprovision` và đọc `password.txt` / `pass.txt`.
- **UDID Helper & Apple OCSP Check**: phân tích chi tiết loại profile (`Development` / `Ad-Hoc` / `Distribution`), tóm tắt Entitlements, danh sách UDID, thông báo nhắc trước khi chứng chỉ hết hạn và kiểm tra thu hồi trực tiếp qua `Zsign.checkRevokage`.
- **File Manager Pro**: tạo thư mục, đổi tên, giải nén `.zip` / `.ipa` / `.deb`, nén `.zip`, QuickLook, **Plist XML/Binary Editor** (chỉnh sửa & lưu giữ nguyên định dạng Binary Plist), **Hex Viewer**, xem console log (`Logs/tsign.log`) và quản lý dung lượng từng kho lưu trữ.

### 6. Máy Chủ OTA HTTPS Cục Bộ & Wi-Fi Uploader
- **Local HTTPS OTA Server (`Network.framework` TLS + `backloop.dev` hoặc chứng chỉ TLS tuỳ chỉnh)**: phát `manifest.plist` & stream `.ipa` hỗ trợ HTTP `Range`, cài thẳng bằng `itms-services://`, hỗ trợ đổi cổng OTA và chia sẻ QR trong mạng LAN.
- **4 chế độ giao diện**: `Sáng (Porcelain)` · `Tối (Midnight)` · `Đen (Pure OLED)` · `Hệ thống`, thanh tìm kiếm `.searchable` gốc của iOS, song ngữ **Tiếng Việt / English**, đổi 4 App Icon, khoá **Face ID**.

---

## So sánh nhanh với LCSign / Feather / KSign

| Tính năng | LCSign | Feather | KSign | **T-Sign v2.2.0** |
|---|:---:|:---:|:---:|:---:|
| Native Share Extension (`Open In` + 1-Tap Sign & Install) | ✓ | — | — | **✓ (Tối ưu 1 chạm)** |
| Zsign + OpenSSL On-device Signing | ✓ | ✓ | ✓ | **✓** |
| Self-OTA Auto-Updater (`app-repo.json` + Releases) | — | — | — | **✓** |
| Local TLS OTA + Custom `.p12` Domain/Port + QR LAN | ✓ | ✓ | ✓ | **✓** |
| 17+ Repo Sources + Installed App Update Matcher | Giới hạn | ✓ | ✓ | **✓ (Hợp nhất)** |
| Web IPA Sniffer Browser (`WKWebView`) | ✓ | — | — | **✓** |
| 1-Tap `.zip`/`.ksign` Cert Pack Auto-Import | ✓ | ✓ | ✓ | **✓** |
| PPQ Protection + Clone App Icon Badge | ✓ | ✓ | ✓ | **✓** |
| Custom `Info.plist` KV + Per-PlugIn Toggle + Entitlements | ✓ | ✓ | Giới hạn | **✓** |
| File Manager Pro (Editable Plist + Hex Viewer + ZIP/DEB) | ✓ | — | — | **✓** |
| Batch Signing + Wi-Fi Uploader + Storage Breakdown | ✓ | — | Giới hạn | **✓** |

---

## Cài đặt bản `.ipa` lên iPhone / iPad

Tải file `T-Sign-2.2.0.ipa` từ mục [Releases](../../releases/tag/v2.2.0) hoặc thêm repo chính thức vào T-Sign/AltStore/Feather:
`https://raw.githubusercontent.com/DrStrangeVN/T-Sign-iOS/main/app-repo.json`

1. **TrollStore** (Khuyên dùng nếu thiết bị hỗ trợ): mở `T-Sign-2.2.0.ipa` bằng TrollStore để cài đặt vĩnh viễn không cần gia hạn.
2. **Chứng chỉ Apple Developer (`.p12` + `.mobileprovision`)**: ký bằng Sideloadly, Feather, ESign hoặc dịch vụ ký trực tuyến.
3. **Apple ID miễn phí (7 ngày)**: cài qua **AltStore**, **SideStore** hoặc **Sideloadly** trên macOS/Windows.
4. **Cập nhật từ bản cũ**: vào tab **Cài đặt → Tự cập nhật OTA** để tải và tự ký bản v2.2.0 ngay trên máy.

---

## Tự build từ mã nguồn (macOS + Xcode)

```bash
brew install xcodegen
git clone https://github.com/DrStrangeVN/T-Sign-iOS.git
cd T-Sign-iOS
make certs    # Tải chứng chỉ TLS loopback từ backloop.dev
make project  # Sinh T-Sign.xcodeproj bằng XcodeGen
make test     # Chạy 18 unit test trên iOS Simulator
make ipa      # Đóng gói build/T-Sign-2.2.0.ipa
```

---

## Giấy phép & Ghi nhận
- Xây dựng với [claration/zsign](https://github.com/claration/zsign), [ZIPFoundation](https://github.com/weichsel/ZIPFoundation), [OpenSSL](https://github.com/krzyzanowskim/OpenSSL) và chứng chỉ loopback TLS từ [backloop.dev](https://backloop.dev).
