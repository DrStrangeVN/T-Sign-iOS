# T-Sign v2.4.1 — Pro On-Device iOS IPA Signer, 25+ IPA & 8 APT Tweak Hub, Anti-Revoke DNS & Self-Updater

**T-Sign** là ứng dụng ký và cài đặt ứng dụng iOS trực tiếp trên thiết bị (on-device IPA signer, tweak hub & multi-source app store), hội tụ các tính năng mạnh nhất từ **LCSign 1.5**, **Feather**, **KSign**, **ESign**, **TrollApps** và **AltStore/SideStore** trên nền giao diện **Apple Borderless Porcelain / Midnight / Pure OLED** chuẩn iOS 17+ / iOS 26 Liquid Glass.

---

## Điểm Mới Đột Phá Ở v2.4.1 (Hotfix Chuyên Sâu Ký & Cài IPA)

- **Vá triệt để lỗi văng Share Extension (`TSignShareExtension`)**: sửa lỗi ABI gọi `openURL:options:completionHandler:` bằng đúng kiểu `NSURL` và `@convention(block)` (`ShareOpenURLDispatcher`), bổ sung `ProcessInfo.performExpiringActivity` giữ tiến trình truyền loopback `127.0.0.1` sống khi chuyển app và tự động nhảy thẳng vào màn hình Cài đặt nhanh trong T-Sign.
- **Vá tận gốc lỗi cài IPA trên chứng chỉ Explicit (`HH34UVC32L.app.*`)**:
  - Tự động nhận diện `explicitBundleID` từ hồ sơ `.mobileprovision`, tự khớp `CFBundleIdentifier` của ứng dụng theo chứng chỉ, tự tắt hậu tố PPQ ngẫu nhiên và tự loại bỏ `PlugIns/*.appex` + `Watch/` không tương thích với chứng chỉ đơn-AppID.
  - Vá bộ lọc entitlements trong `Packages/Zsign/src/archo.cpp` và `MachOPatcher.swift` cho cả chứng chỉ Explicit lẫn Wildcard: loại bỏ mọi wildcard template không hợp lệ (`associated-domains = "*"`, `pass-type-identifiers`, `ubiquity-container-identifiers`), mở rộng cụ thể `keychain-access-groups` & `ubiquity-kvstore-identifier`, chuẩn hóa `ClassKit-environment` / `appattest-environment` từ mảng sang chuỗi đơn chuẩn iOS và loại bỏ entitlement macOS (`system-extension.install`).
- **Popup Cài Đặt Nhanh chuẩn LCSign (`QuickInstallSheet`)**: hiển thị biểu tượng IPA thật, trạng thái Đã ký/Chưa ký + phiên bản, thẻ Metadata đầy đủ, khung **Chỉnh sửa trước khi cài** (Tên + Bundle ID trực tiếp + nút 1 chạm **Dùng Bundle ID chứng chỉ**), bộ chọn chứng chỉ gọn nhẹ cùng hàng nút *Huỷ · Lưu vào Thư viện · Ký & Cài đặt · Cài trực tiếp · Phòng ký Studio*.
- **Bảo vệ phiên truyền OTA bền vững**: giữ `LocalOTAServer` và `BackgroundKeepAlive` sống tối đa 120 giây ngay cả khi người dùng đóng sheet sau khi bấm *Cài đặt* trên hộp thoại iOS.

---

## Điểm Mới Ở v2.4.0

### 1. Thư Viện Mở Rộng: 25 Kho IPA Sống + 8 Kho Tweak APT (`.deb` / `.dylib`)
- **25 kho IPA đã kiểm chứng trực tiếp (`DefaultSources.json`)**: 24 kho bật sẵn (~1.400+ app sạch gồm *AltStore Official, SideStore, Delta/Provenance, Scarlet, WuXu Library, SwaggyP36000 ESign, Cypwn, SultanMods, EeveeSpotify, DriftyWinds, YTLitePlus, uYouEnhanced, Enmity, SpotC++, iSH, UTM, LiveContainer*...) cộng thêm **AppTesters Mega Repo (10.900+ app)** mở khóa 1 chạm ngay trên thanh banner khi cần.
- **8 kho Tweak APT tích hợp (`DefaultTweakRepos.json` & `TweakRepoEngine`)**: *PoomSmart, Paisseon (Satella), CyPwn Tweak Repo, ElleKit Official, SparkDev, Alias20, Havoc, Chariz* — giải nén `Packages.gz` cục bộ bằng `zlib`, duyệt tìm kiếm, lọc theo nguồn và tải thẳng `.deb` về kho Tweak để tiêm vào IPA.
- **Gộp Mirror đa nguồn (`StoreApp.mirrors`) & Khám phá thông minh**: gộp tự động ứng dụng trùng Bundle ID từ nhiều nguồn, chọn nguồn tải nhanh nhất trong trang chi tiết, dải **"Mới cập nhật 7 ngày"**, đo độ trễ từng repo (`latencyMs`) và **chia sẻ/nhập cả bộ nguồn qua mã QR** (`tsign://import-sources?data=...`).

### 2. Trình Tạo & Cài 1 Chạm DNS Anti-Revoke (`.mobileconfig`)
- **`AntiRevokeDNSGenerator` + `MobileConfigInstallServer`**: tạo hồ sơ cấu hình Apple chuẩn `com.apple.dnsSettings.managed` ngay trên máy và phục vụ qua HTTP cục bộ (`application/x-apple-aspen-config`) để mở Safari cài đặt 1 chạm hoặc xuất file `.mobileconfig`.
- **6 chế độ linh hoạt**: Mặc định **Chặn cục bộ không chậm mạng (`Local Blackhole`)** dùng quy tắc `OnDemandRules` (`EvaluateConnection` → `ConnectIfNeeded` chỉ áp lên tên miền Apple OCSP/PPQ, các kết nối khác `Disconnect`), cùng tùy chọn DoH **NextDNS (ID riêng)**, **AdGuard DNS**, **Cloudflare**, **Quad9**, **Custom DoH** và danh sách tên miền chặn có thể tùy chỉnh.

### 3. Trình Tải Nền Thật (`URLSession.background`) & Khôi Phục Sao Lưu Workspace
- **Tải nền thật qua `TurboDownloadManager`**: dùng `URLSessionConfiguration.background(withIdentifier: "com.tsign.ios.bgdownload")` tích hợp `TSignAppDelegate`, lưu hàng đợi `downloads_queue.json` cùng tệp `resume/*.resume` xuống đĩa để tiếp tục tải ngay cả khi thoát app hoặc khóa màn hình.
- **Khôi phục Workspace từ bản sao lưu (`.zip`)**: bổ sung `importWorkspaceBackupAsync` hỗ trợ kiểm tra chống zip-slip, tự khôi phục chứng chỉ, danh sách kho IPA, kho Tweak, cài đặt ký và báo cáo tổng hợp chi tiết sau khi phục hồi.

### 4. Nâng Cấp Giao Diện & Trải Nghiệm Đẳng Cấp App Store (Zero `strokeBorder`)
- **Trang Chi Tiết App chuẩn App Store (`AppDetailSheet`)**: trình chuyển đổi Mirror đa nguồn, băng chuyền ảnh chụp màn hình đệm bộ nhớ (`AppIconCache`) hỗ trợ **nhấn phóng to toàn màn hình (`ScreenshotLightboxSheet`)**, lịch sử phiên bản mở rộng đầy đủ, thanh tiến độ tải trực tiếp (Tạm dừng / Tiếp tục) và nút chuyển thẳng sang **LiveContainer** (`livecontainer://`) / **SideStore** (`sidestore://`).
- **Floating Live Task Pill nổi trên Tab Bar**: hiển thị trực tiếp tiến trình đang hoạt động ưu tiên theo OTA đang stream → Zsign đang ký → tải nền đang chạy.
- **Hướng dẫn khởi đầu 3 bước (`OnboardingSheet`)**: dẫn dắt trực quan cho người mới (Nhập chứng chỉ → Bật Anti-Revoke DNS → Cài app từ 25 kho), có thể xem lại bất cứ lúc nào trong Cài đặt.
- **Studio Ký 2 chế độ (`Nhanh` / `Chuyên gia`)**: mặc định chế độ **Nhanh (Cơ bản)** tối giản kèm chú thích tiếng Việt dễ hiểu cho *PPQ Protection* và *Gộp Entitlements*; chuyển sang **Chuyên gia (4 tab)** khi cần chỉnh sâu Mach-O, Info.plist, Tweak, Entitlements.
- **Thao tác vuốt gốc (`.swipeActions`) + Haptics (`TSignHaptics`) & Bento Quick-Tools 2×2**: vuốt nhanh để Ký/Cài/OCSP/Xuất/Xoá trong Thư viện & Chứng chỉ; lưới Bento 2×2 không viền trong Cài đặt truy cập nhanh *Wi-Fi Upload · Bắt IPA Web · Kho Tweak · DNS Anti-Revoke*.

---

## Các Nền Tảng Đã Hoàn Thiện Từ v2.0 → v2.3

- **Vendored Patched `Zsign` (`Packages/Zsign`)**: vá triệt để lỗi mất `embedded.mobileprovision` & nil-callback crash, kiểm tra bất biến hậu ký (`CodeResources`) và mở rộng `application-identifier` cho cả ứng dụng chính lẫn `PlugIns/*.appex`.
- **Semi-Local HTTP OTA (Mặc định) & Local HTTPS CA Chain**: chuẩn Feather/KSign với `HEAD`/`Range` (`206`/`416`), `SFSafariViewController` nội bộ, Live Trace Log, tự loại bỏ wildcard `*.` trên `backloop.dev` và giữ chuỗi Intermediate CA.
- **`MachOPatcher` Thuần Swift**: vá slice `arm64e` cho iOS 26+, bật **Force Liquid Glass (`SDK 26`)**, hợp nhất Entitlements giữ Keychain Groups, chế độ **Chỉ sửa IPA (Modify-Only)**, đồng bộ PlugIns/`.lproj`, tiêm `.dylib`/`.deb`/`.framework`/`.bundle`/`.appex` và **Bulk Install Queue**.
- **Native iOS Share Extension (`TSignShareExtension.appex`) & 1-Tap Quick Install**: nhận tệp `.ipa`/`.tipa`/`.zip`/`.deb` từ Files, Telegram, Zalo, Safari qua cầu nối HTTP `127.0.0.1`, ký và bật cài đặt iOS trong 1 chạm.
- **OpenSSL 3.x PBES2 `.p12` & OCSP Checker**: giải mã mọi chuẩn `.p12` mới/cũ, tự đọc `pass.txt` (`Password: ...`), kiểm tra khớp `.p12` ↔ `.mobileprovision` và trạng thái thu hồi Apple OCSP.
- **Self-OTA Auto-Updater (SHA-256 + 3 Chiến lược)**: cập nhật đè qua OTA, cài song song đổi Bundle ID, hoặc tải & xuất IPA.

---

## So Sánh Tính Năng (v2.4.1)

| Tính năng | LCSign | Feather | KSign | **T-Sign v2.4.1** |
|---|:---:|:---:|:---:|:---:|
| Vendored Patched Zsign (`embedded.mobileprovision` + Invariant Check) | ✓ | ✓ | ✓ | **✓ (Đã vá tận gốc)** |
| Semi-Local HTTP OTA + Local HTTPS CA Chain + HEAD/Range | Giới hạn | ✓ | ✓ | **✓ (Cả 2 chế độ)** |
| Mach-O `arm64e` Fixup + SDK 26 Liquid Glass + Entitlements Merging | — | Một phần | Một phần | **✓ (Thuần Swift)** |
| Kho IPA & Kho Tweak APT (`.deb`/`.dylib`) tích hợp | Một phần | Chỉ IPA | Chỉ IPA | **✓ (25 IPA + 8 APT)** |
| Anti-Revoke DNS (`.mobileconfig` Local Blackhole + DoH 1 chạm) | — | — | Giới hạn | **✓ (Tích hợp sẵn)** |
| Tải nền `URLSession.background` + Resume + Floating Live Pill | — | — | — | **✓** |
| Trang Chi Tiết App (Mirror Switcher + Ảnh Zoom + LiveContainer/SideStore) | Cơ bản | Tốt | Cơ bản | **✓ (App Store-grade)** |
| Native Share Extension (`127.0.0.1`) + 1-Tap Quick Install + Swipe Actions | ✓ | — | — | **✓** |
| Studio Ký Nhanh/Chuyên gia + Onboarding 3 bước + Bento 2×2 | — | Một phần | — | **✓** |
| Sao lưu & Khôi phục toàn bộ Workspace (`.zip`) + Chia sẻ bộ nguồn QR | — | Một phần | — | **✓** |
| Self-OTA Auto-Updater (SHA-256 + 3 Chiến lược) | — | — | — | **✓** |

---

## Cài Đặt Bản `.ipa` Lên iPhone / iPad

Tải file `T-Sign-2.4.1.ipa` từ mục [Releases](../../releases/tag/v2.4.1) hoặc thêm repo chính thức vào T-Sign / AltStore / Feather:
`https://raw.githubusercontent.com/DrStrangeVN/T-Sign-iOS/main/app-repo.json`

1. **TrollStore** (Khuyên dùng nếu thiết bị hỗ trợ): mở `T-Sign-2.4.1.ipa` bằng TrollStore để cài đặt vĩnh viễn.
2. **Chứng chỉ Apple Developer (`.p12` + `.mobileprovision`)**: ký bằng Sideloadly, Feather, ESign hoặc dịch vụ ký trực tuyến.
3. **Apple ID miễn phí (7 ngày)**: cài qua **AltStore**, **SideStore** hoặc **Sideloadly** trên macOS/Windows.
4. **Cập nhật từ bản cũ**: vào tab **Cài đặt → Tự cập nhật OTA** để tải, kiểm tra SHA-256 và cài bản v2.4.1 ngay trên máy.

---

## Tự Build Từ Mã Nguồn (macOS + Xcode)

```bash
brew install xcodegen
git clone https://github.com/DrStrangeVN/T-Sign-iOS.git
cd T-Sign-iOS
make certs    # Tải chứng chỉ TLS loopback từ backloop.dev
make project  # Sinh T-Sign.xcodeproj bằng XcodeGen (dùng Packages/Zsign nội bộ)
make test     # Chạy 45 unit test trên iOS Simulator
make ipa      # Đóng gói build/T-Sign-2.4.1.ipa (arm64 app + Share Extension)
```

---

## Giấy Phép & Ghi Nhận
- Xây dựng với vendored patched [Zsign](Packages/Zsign) (dựa trên [claration/zsign](https://github.com/claration/zsign)), [ZIPFoundation](https://github.com/weichsel/ZIPFoundation), [OpenSSL](https://github.com/krzyzanowskim/OpenSSL) và chứng chỉ loopback TLS từ [backloop.dev](https://backloop.dev).
