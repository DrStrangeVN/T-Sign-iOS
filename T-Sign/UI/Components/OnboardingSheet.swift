// language: Swift, file: OnboardingSheet.swift, target: iOS 17+ / Swift 5.9

import SwiftUI

struct OnboardingSheet: View {
    @EnvironmentObject var store: WorkspaceStore
    @Environment(\.tAppIOSPalette) var palette
    @Environment(\.dismiss) var dismiss

    var onRequestImportCert: (() -> Void)? = nil

    @State private var pageIndex: Int = 0

    private struct OnboardingSlide: Identifiable {
        let id: Int
        let icon: String
        let topColor: Color
        let bottomColor: Color
        let titleVi: String
        let titleEn: String
        let bodyVi: String
        let bodyEn: String
        let highlightsVi: [String]
        let highlightsEn: [String]
    }

    private var slides: [OnboardingSlide] {
        [
            OnboardingSlide(
                id: 0,
                icon: "checkmark.seal.fill",
                topColor: palette.accent,
                bottomColor: Color(tAppHex: 0x0EA5E9),
                titleVi: "Ký IPA & Chứng chỉ 1 chạm",
                titleEn: "One-Tap Signing & Certs",
                bodyVi: "Hỗ trợ gói chứng chỉ .zip / .ksign / .p12 + .mobileprovision (kể cả legacy OpenSSL), tự kiểm tra OCSP hoặc ký Ad-Hoc cho TrollStore.",
                bodyEn: "Import .zip, .ksign, or .p12 + .mobileprovision (including legacy OpenSSL), check OCSP status, or Ad-Hoc sign for TrollStore.",
                highlightsVi: [
                    "Nhân bản app song song (Clone + Badge Icon)",
                    "Tự sửa lỗi arm64e iOS 26 & gộp Keychain Entitlements",
                    "Chế độ Nhanh cho người mới · Chuyên gia cho mod sâu"
                ],
                highlightsEn: [
                    "Clone apps side-by-side with custom Icon Badges",
                    "Auto arm64e fixup for iOS 26 & Keychain entitlement merging",
                    "Quick Mode for 1-tap signing · Expert Mode for deep mods"
                ]
            ),
            OnboardingSlide(
                id: 1,
                icon: "shield.lefthalf.filled.badge.checkmark",
                topColor: Color(tAppHex: 0x10B981),
                bottomColor: Color(tAppHex: 0x06B6D4),
                titleVi: "Semi-Local OTA & DNS Chống Thu Hồi",
                titleEn: "Semi-Local OTA & Anti-Revoke DNS",
                bodyVi: "Cài đặt ứng dụng trực tiếp trên iPhone không cần chứng chỉ SSL hết hạn và tạo hồ sơ DNS .mobileconfig chặn Apple OCSP/PPQ cục bộ.",
                bodyEn: "Install signed IPAs reliably via Semi-Local HTTP loopback and generate an Apple .mobileconfig DNS profile to block OCSP/PPQ checks.",
                highlightsVi: [
                    "Semi-Local HTTP chạy ngay tại 127.0.0.1 không lỗi SSL",
                    "Chia sẻ IPA từ Files/Telegram → chọn 'Cài luôn với T-Sign'",
                    "Cài hồ sơ DNS Anti-Revoke 1 chạm trực tiếp qua Safari"
                ],
                highlightsEn: [
                    "Semi-Local HTTP on 127.0.0.1 immune to expired TLS certs",
                    "Share IPAs from Files/Telegram → Quick Install with T-Sign",
                    "1-tap Anti-Revoke DNS .mobileconfig installer via Safari"
                ]
            ),
            OnboardingSlide(
                id: 2,
                icon: "square.stack.3d.up.fill",
                topColor: Color(tAppHex: 0x3D68FF),
                bottomColor: Color(tAppHex: 0x8B5CF6),
                titleVi: "25+ Kho IPA & 8 Kho Tweak Online",
                titleEn: "25+ IPA Repos & 8 Tweak Feeds",
                bodyVi: "Kho nguồn xác thực 100% tự gom nhiều mirror cho cùng một ứng dụng, tích hợp tải nền background và Kho Tweak APT (.deb/.dylib) trực tuyến.",
                bodyEn: "100% verified repositories with automatic multi-source mirror grouping, background downloads, and live APT Tweak (.deb/.dylib) feeds.",
                highlightsVi: [
                    "Chuyển nguồn mirror & xem lịch sử toàn bộ phiên bản",
                    "Tải Tweak (.deb/.dylib) trực tiếp vào Kho Tweak để nhúng",
                    "Xuất/Nhập toàn bộ chứng chỉ & cài đặt qua tệp sao lưu .zip"
                ],
                highlightsEn: [
                    "Switch source mirrors & browse full version history",
                    "Download .deb/.dylib tweaks directly into Tweak Vault",
                    "Full workspace backup & restore via portable .zip archives"
                ]
            )
        ]
    }

    var body: some View {
        NavigationStack {
            ZStack {
                palette.canvas.ignoresSafeArea()

                VStack(spacing: 18) {
                    TabView(selection: $pageIndex) {
                        ForEach(slides) { slide in
                            slideView(slide)
                                .tag(slide.id)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))

                    HStack(spacing: 8) {
                        ForEach(slides) { slide in
                            Button {
                                TSignHaptics.light()
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                    pageIndex = slide.id
                                }
                            } label: {
                                Capsule(style: .continuous)
                                    .fill(slide.id == pageIndex ? palette.accent : palette.secondaryText.opacity(0.32))
                                    .frame(width: slide.id == pageIndex ? 22 : 7, height: 7)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.t("Trang \(slide.id + 1)", "Page \(slide.id + 1)", lang: store.language))
                        }
                    }
                    .padding(.vertical, 4)

                    VStack(spacing: 10) {
                        if pageIndex < slides.count - 1 {
                            Button {
                                TSignHaptics.light()
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                    pageIndex += 1
                                }
                            } label: {
                                Text(L10n.t("Tiếp tục", "Continue", lang: store.language))
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 15)
                                    .background(palette.accent)
                                    .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        } else {
                            Button {
                                TSignHaptics.success()
                                store.hasCompletedOnboarding = true
                                dismiss()
                            } label: {
                                Text(L10n.t("Bắt đầu dùng T-Sign", "Start Using T-Sign", lang: store.language))
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 15)
                                    .background(palette.accent)
                                    .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                            }
                            .buttonStyle(.plain)

                            if store.certificates.isEmpty, let onRequestImportCert {
                                Button {
                                    TSignHaptics.light()
                                    store.hasCompletedOnboarding = true
                                    dismiss()
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                        onRequestImportCert()
                                    }
                                } label: {
                                    Label(L10n.t("Nhập chứng chỉ (.zip / .p12) ngay", "Import Certificate (.zip / .p12) Now", lang: store.language), systemImage: "key.fill")
                                        .font(.system(size: 14.5, weight: .semibold))
                                        .foregroundStyle(palette.accent)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 13)
                                        .background(palette.editPillBg)
                                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 16)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("Bỏ qua", "Skip", lang: store.language)) {
                        store.hasCompletedOnboarding = true
                        dismiss()
                    }
                    .font(.system(size: 15, weight: .medium))
                }
            }
        }
        .interactiveDismissDisabled(false)
    }

    private func slideView(_ slide: OnboardingSlide) -> some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 18) {
                BentoSolidVectorGlyph(
                    systemName: slide.icon,
                    topColor: slide.topColor,
                    bottomColor: slide.bottomColor
                )
                .scaleEffect(1.9)
                .frame(width: 72, height: 72)
                .padding(.top, 16)

                VStack(spacing: 8) {
                    Text(store.language == .vi ? slide.titleVi : slide.titleEn)
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                        .multilineTextAlignment(.center)

                    Text(store.language == .vi ? slide.bodyVi : slide.bodyEn)
                        .font(.system(size: 14.5))
                        .foregroundStyle(palette.secondaryText)
                        .multilineTextAlignment(.center)
                        .lineSpacing(3)
                }
                .padding(.horizontal, 8)

                VStack(alignment: .leading, spacing: 12) {
                    let points = store.language == .vi ? slide.highlightsVi : slide.highlightsEn
                    ForEach(points, id: \.self) { point in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(slide.topColor)
                                .padding(.top, 1)
                            Text(point)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(palette.primaryText)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(16)
                .tAppBorderlessCard(palette: palette, cornerRadius: 18)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 28)
        }
    }
}
