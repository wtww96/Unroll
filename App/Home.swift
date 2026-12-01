import SwiftUI
import Photos
import UserNotifications

/**
 Unroll 主程序负责展示本机采集记录和长图。
 */
@main
struct ScrollStitchApp: App {
    var body: some Scene { WindowGroup { Home().preferredColorScheme(.light) } }
}

/**
 主页提供录制入口，并在回到前台时接收扩展的结果。
 */
struct Home: View {
    /**
     主页当前呈现的录制、指引或单次采集结果。
     */
    private enum Panel: Identifiable {
        case guide, result(CaptureSession)
        var resultID: UUID? {
            if case .result(let entry) = self { return entry.id }
            return nil
        }

        var id: String {
            switch self {
            case .guide: "guide"
            case .result(let entry): entry.id.uuidString
            }
        }
    }

    @Environment(\.scenePhase) private var scenePhase
    @State private var library = CaptureLibrary()
    @State private var panel: Panel?
    // 批量删除本机记录前，先显示系统确认面板。
    @State private var confirmClear = false
    // 今天和昨天用相对日期，其余记录显示本地日期及时间。
    private static let historyDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    var body: some View {
        let captures = library.entries.filter { $0.status == .complete }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("滚动长截屏").font(.system(size: 37, weight: .bold, design: .rounded))
                    Text("在要截取的页面，长按控制中心的「录屏」，选择「Unroll」开始共享。")
                        .font(.subheadline).foregroundStyle(Ink.quiet).lineSpacing(3)
                }
                Button { panel = .guide } label: {
                    HStack(spacing: 16) {
                        Image("BrandMark").resizable().frame(width: 52, height: 52)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .accessibilityHidden(true)
                        Text("长截屏使用指南").font(.headline)
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .accessibilityHidden(true)
                    }
                    .padding(16)
                    .foregroundStyle(Color(red: 0.14, green: 0.12, blue: 0.11))
                    .background(Color(red: 0.94, green: 0.91, blue: 0.87),
                                in: RoundedRectangle(cornerRadius: 20))
                }
                .buttonStyle(.plain)
                Divider()
                HStack(alignment: .firstTextBaseline) {
                    Text("最近截屏").font(.title3.bold())
                    Text("保留 7 天").font(.caption).foregroundStyle(Ink.quiet)
                    Spacer()
                    if !captures.isEmpty {
                        Button("清空", role: .destructive) { confirmClear = true }
                            .font(.subheadline)
                            .frame(minHeight: 44)
                            .alert("清空最近截屏？", isPresented: $confirmClear) {
                                Button("清空本机记录", role: .destructive) { library.clearFinished() }
                                Button("取消", role: .cancel) {}
                            } message: {
                                Text("将删除已完成和失败的截屏记录。已保存到相册的图片会保留。")
                            }
                    }
                }
                if captures.isEmpty {
                    HStack(spacing: 12) {
                        Image(systemName: "rectangle.stack").font(.title2).foregroundStyle(Ink.quiet)
                        VStack(alignment: .leading, spacing: 5) {
                            Text("还没有长截图").font(.subheadline.bold())
                            Text("录制结束后在这里查看长图。可在使用指南里开启自动存到照片。").font(.footnote).foregroundStyle(Ink.quiet)
                        }
                    }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Ink.line, style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
                } else {
                    ForEach(captures) { entry in
                        Button { panel = .result(entry) } label: {
                            HStack(spacing: 14) {
                                CaptureThumbnail(entry: entry)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(Self.historyDate.string(from: entry.date))
                                        .font(.headline)
                                    CaptureImageInfo(entry: entry).font(.subheadline).foregroundStyle(Ink.quiet)
                                    if entry.isPartial { Label("部分长图", systemImage: "rectangle.dashed").font(.caption) }
                                    if entry.canSaveToAlbum { Text("仅在 Unroll").font(.caption) }
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.footnote)
                            }
                        }
                        .contextMenu {
                            if let url = try? entry.imageURL() {
                                ShareLink(item: url) { Label("分享原图", systemImage: "square.and.arrow.up") }
                            }
                        }
                        Divider()
                    }
                }
            }.padding(.horizontal, 24).padding(.top, 12).padding(.bottom, 32)
        }
        .scrollIndicators(.hidden, axes: .vertical)
        .background(Ink.paper).foregroundStyle(Ink.green).tint(Ink.green)
        .sheet(item: $panel) { item in
            switch item {
            case .guide: Guide(lastFailure: library.entries.first { $0.status == .failed })
            case .result(let entry): ResultView(entry: entry, library: library)
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await library.refresh(keeping: panel?.resultID)
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
        .alert("截屏记录操作失败", isPresented: Binding(get: { library.errorText != nil }, set: { if !$0 { library.errorText = nil } })) {
            Button("好") { library.errorText = nil }
        } message: { Text(library.errorText ?? "") }
    }

}

/**
 最近截屏使用原始 PNG 的缩略图，固定大小的窗口从顶部显示页面内容。
 */
private struct CaptureThumbnail: View {
    let entry: CaptureSession
    // 仅持有列表所需的低分辨率图像，记录滚出列表后可由 SwiftUI 回收。
    @State private var thumbnail: CGImage?
    // 文件丢失或损坏时仍可进入记录查看详情。
    @State private var unavailable = false

    var body: some View {
        ZStack(alignment: .top) {
            Ink.paper
            if let thumbnail {
                Image(decorative: thumbnail, scale: 1)
                    .resizable().scaledToFill()
                    .frame(width: 54, height: 62, alignment: .top)
            } else if unavailable {
                Image(systemName: "photo").foregroundStyle(.secondary)
                    .frame(width: 54, height: 62)
            }
        }
        .frame(width: 54, height: 62)
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Ink.line))
        .accessibilityHidden(true)
        .task(id: entry.id) {
            guard thumbnail == nil else { return }
            do {
                let image = try await entry.loadPreview(maxPixelSize: 640)
                try Task.checkCancellation()
                thumbnail = image
            } catch is CancellationError {} catch {
                unavailable = true
                CaptureSession.log.error("读取长图缩略图失败：\(error.localizedDescription, privacy: .public)")
            }
        }
    }
}

/**
 用系统录屏的真实操作顺序说明如何截取其他 App 的内容。
 */
private struct Guide: View {
    // 最近一次失败仅用于按需分享诊断。
    let lastFailure: CaptureSession?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    // 返回系统设置后重新读取实际授权，不将用户选择单独缓存到磁盘。
    @State private var photos = PHPhotoLibrary.authorizationStatus(for: .addOnly)
    @State private var notifications: UNAuthorizationStatus = .notDetermined
    @State private var permissionError: String?
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    guideStep("1. 长按系统「录屏」", "先打开要截的页面，从屏幕右上角向下滑。找到圆圈里有实心圆点的按钮，按住直到出现共享列表。按钮的位置可能不同，录制时会变红。") {
                        Image("GuideRecording").resizable().aspectRatio(236.0 / 346, contentMode: .fit)
                            .overlay {
                                GeometryReader { area in
                                    let scale = area.size.width / 236
                                    Circle().strokeBorder(.yellow, lineWidth: 3)
                                        .frame(width: 110 * scale, height: 110 * scale)
                                        .position(x: 62 * scale, y: 178 * scale)
                                }
                            }.frame(height: 172)
                    }
                    Text("找不到录屏按钮？在控制中心长按空白处，点「添加控制」，搜索并添加「屏幕录制」。")
                        .font(.footnote).foregroundStyle(Ink.quiet)
                    Divider()
                    guideStep("2. 选择「Unroll」，点「开始共享」", "上下滑动列表找到「Unroll」。当右侧出现勾选标记，点面板底部的「开始共享」（部分系统显示「开始直播」）。") {
                        // 按原图比例显示真机上的共享面板，保留选中标记和底部确认键。
                        Color.clear.aspectRatio(888.0 / 756, contentMode: .fit)
                            .overlay {
                                GeometryReader { area in
                                    let scale = area.size.width / 888
                                    Image("GuideBroadcast").resizable()
                                        .frame(width: area.size.width, height: 1758 * scale)
                                        .offset(y: -500 * scale)
                                    // 用当前品牌绘制选中行，其余区域沿用系统共享面板实拍。
                                    HStack(spacing: 48 * scale) {
                                        Image("BrandMark").resizable()
                                            .frame(width: 78 * scale, height: 78 * scale)
                                            .clipShape(RoundedRectangle(cornerRadius: 18 * scale))
                                        Text("Unroll").font(.system(size: 42 * scale, weight: .medium))
                                        Spacer()
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 42 * scale, weight: .semibold))
                                    }
                                    .foregroundStyle(.white)
                                    .padding(.leading, 44 * scale).padding(.trailing, 62 * scale)
                                    .frame(width: 758 * scale, height: 137 * scale)
                                    .background(LinearGradient(colors: [Color(red: 0.14, green: 0.25, blue: 0.28),
                                                                        Color(red: 0.37, green: 0.36, blue: 0.36)],
                                                               startPoint: .leading, endPoint: .trailing))
                                    .offset(x: 65 * scale, y: 262 * scale)
                                }
                            }.clipped().clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    Divider()
                    guideStep("3. 等红点出现，再滚动", "收起控制中心。看到屏幕顶部的红色录制指示后，用手指向上慢慢滑动，连续看同一页下面的内容。") {
                        HStack(spacing: 18) {
                            Image(systemName: "record.circle.fill").foregroundStyle(.red)
                                .padding(.horizontal, 20).padding(.vertical, 7)
                                .background(.black, in: Capsule())
                            Label("向上滑动", systemImage: "hand.draw.fill")
                        }.font(.headline)
                    }
                    Divider()
                    guideStep("4. 停止录制，查看长图", "点屏幕顶部的红色录制指示，确认「停止录制」。允许添加照片后，长图会自动存入「照片」，也可以在 Unroll 的「最近截屏」查看。") {
                        HStack(spacing: 12) {
                            Label("停止录制", systemImage: "stop.fill")
                            Image(systemName: "arrow.right")
                            Label("照片", systemImage: "photo")
                        }.font(.headline)
                    }
                    Divider()
                    VStack(alignment: .leading, spacing: 12) {
                        Text("保存与提醒").font(.headline)
                        Text("开启后会自动保存到「照片」，并在截屏结束时通知你结果。可分别设置。")
                            .font(.footnote).foregroundStyle(Ink.quiet)
                        Button(photos == .authorized || photos == .limited ? "自动存到照片已开启" : "设置自动存到照片") {
                            Task {
                                if photos == .notDetermined { photos = await PHPhotoLibrary.requestAuthorization(for: .addOnly) }
                                else { openURL(URL(string: UIApplication.openSettingsURLString)!) }
                            }
                        }
                        Button(notifications == .authorized || notifications == .provisional ? "截屏结果提醒已开启" : "设置截屏结果提醒") {
                            Task {
                                if notifications == .notDetermined {
                                    do { _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) }
                                    catch { permissionError = error.localizedDescription }
                                    notifications = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
                                } else { openURL(URL(string: UIApplication.openSettingsURLString)!) }
                            }
                        }
                    }
                    if let entry = lastFailure {
                        Divider()
                        ShareLink(item: failureReport(entry)) {
                            Label("分享最近一次失败诊断", systemImage: "square.and.arrow.up")
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
            }.background(Ink.paper).foregroundStyle(Ink.green)
                .task(id: scenePhase) {
                    photos = PHPhotoLibrary.authorizationStatus(for: .addOnly)
                    notifications = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
                }
                .alert("无法设置提醒", isPresented: Binding(get: { permissionError != nil }, set: { if !$0 { permissionError = nil } })) {
                    Button("好") { permissionError = nil }
                } message: { Text(permissionError ?? "") }
                .navigationTitle("长截屏使用指南").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
    private func guideStep<Illustration: View>(_ title: String, _ instructions: String,
                                                @ViewBuilder illustration: () -> Illustration) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            illustration()
                .foregroundStyle(.white).padding(12)
                .frame(maxWidth: .infinity).background(Ink.green, in: RoundedRectangle(cornerRadius: 14))
                .accessibilityHidden(true)
            Text(instructions).font(.subheadline).lineSpacing(3)
        }
    }

    private func failureReport(_ entry: CaptureSession) -> String {
        var lines = ["Unroll · 截屏诊断", entry.date.formatted(date: .abbreviated, time: .standard),
                     entry.message ?? "未记录失败原因"]
        if let stats = entry.sampling {
            lines.append("已采集 \(stats.frames) 帧")
            if stats.intervals > 0 {
                let average = stats.totalInterval * 1000 / Double(stats.intervals)
                lines.append(String(format: "采样间隔：平均 %.0f 毫秒，最长 %.0f 毫秒", average, stats.maxInterval * 1000))
            }
        }
        if let stats = entry.matchDiagnostics {
            lines.append("扫描 \(stats.frames) 帧，排除浮层 \(stats.excluded) 帧")
            for reason in ScrollAlignment.Rejection.allCases {
                if let count = stats.rejections[reason.rawValue] {
                    lines.append("\(reason.explanation)：\(count) 次比较")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

}
