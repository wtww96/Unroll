import SwiftUI
import ImageIO
import Photos

/**
 展示长图与保存状态，提供缩放、相册补存和原图或裁切副本的分享入口。
 */
struct ResultView: View {
    let entry: CaptureSession
    let library: CaptureLibrary
    @Environment(\.dismiss) private var dismiss
    // 放大浏览可读原图细节，分享直接使用磁盘上的 PNG。
    @State private var preview: CGImage?
    @State private var fileURL: URL?
    @State private var notice: String?
    @State private var retryAvailable = false
    @State private var confirmDelete = false

    // 补存使用最新事务结果，避免重复点击；回到前台时根据真实权限提供下一步。
    @State private var savedEntry: CaptureSession?
    // 事务进行中禁用补存按钮。
    @State private var saving = false
    // 裁切面板只操作临时分享副本。
    @State private var showCrop = false
    @State private var albumAccess = PHPhotoLibrary.authorizationStatus(for: .addOnly)
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    var body: some View {
        let current = savedEntry ?? entry
        NavigationStack {
            ZStack {
                if let preview {
                    ZoomPreview(image: preview)
                } else if entry.status == .complete && notice == nil {
                    ProgressView().padding()
                }
            }
            .frame(maxWidth: .infinity)
            .background(Ink.line.opacity(0.72))
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    if entry.status == .complete {
                        ViewThatFits(in: .horizontal) {
                            HStack {
                                Label("截图信息", systemImage: "info.circle").font(.subheadline.bold())
                                Spacer()
                                CaptureImageInfo(entry: entry, includesFormat: true).font(.caption).foregroundStyle(Ink.quiet)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text("截图信息").bold()
                                CaptureImageInfo(entry: entry, includesFormat: true).font(.caption).foregroundStyle(Ink.quiet)
                            }
                        }
                    }
                    if let info = entry.message {
                        Text(info).font(.subheadline).foregroundStyle(Ink.quiet)
                    }
                    if current.canSaveToAlbum {
                        HStack {
                            Text("仅在 Unroll · 保留 7 天").font(.footnote)
                            Spacer()
                            Button(saving ? "正在保存…" : (albumAccess == .denied ? "前往设置" : "保存到照片")) {
                                Task { await saveToPhotos() }
                            }.disabled(saving)
                        }
                    } else if let issue = current.albumMessage {
                        Text(issue.replacingOccurrences(of: "接页", with: "Unroll"))
                            .font(.subheadline).foregroundStyle(Ink.quiet)
                    }
                    if retryAvailable {
                        Button("重新生成") {
                            Task { await library.retry(entry) }
                            dismiss()
                        }.buttonStyle(ActionStyle())
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18).padding(.vertical, 12)
                .background(Ink.paper)
                .overlay(alignment: .bottom) { Divider() }
            }
                .navigationTitle(entry.status == .complete ? "长图预览" : "采集结果").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                    ToolbarItem(placement: .primaryAction) {
                        Button("删除", systemImage: "trash", role: .destructive) { confirmDelete = true }
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    if let fileURL {
                        HStack {
                            Button { showCrop = true } label: {
                                Image(systemName: "crop").frame(width: 48, height: 48)
                            }.accessibilityLabel("裁切长图").disabled(preview == nil)
                            ShareLink(item: fileURL) {
                                Label("分享长图", systemImage: "square.and.arrow.up")
                            }.buttonStyle(ActionStyle())
                        }
                        .padding(.horizontal, 18).padding(.vertical, 8).background(Ink.paper)
                    }
                }
        }.tint(Ink.green)
            .sheet(isPresented: $showCrop) {
                if let preview, let fileURL { CropSheet(preview: preview, source: fileURL) }
            }
            .task(id: scenePhase) { albumAccess = PHPhotoLibrary.authorizationStatus(for: .addOnly) }
            .task {
                do {
                    if entry.status == .failed {
                        retryAvailable = FileManager.default.fileExists(atPath: try entry.framesURL().path)
                        return
                    }
                    let url = try entry.imageURL()
                    fileURL = url
                    preview = try await entry.loadPreview(maxPixelSize: max(entry.width, entry.height, 1))
                } catch { notice = error.localizedDescription }
            }
            .alert("操作未完成", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                Button("好") { notice = nil }
            } message: { Text(notice ?? "") }
            .confirmationDialog("删除这次采集？", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("删除本机记录", role: .destructive) { library.remove(entry); dismiss() }
                Button("取消", role: .cancel) {}
            }
    }

    @MainActor private func saveToPhotos() async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        var status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if status == .denied {
            openURL(URL(string: UIApplication.openSettingsURLString)!)
            return
        }
        if status == .notDetermined { status = await PHPhotoLibrary.requestAuthorization(for: .addOnly) }
        albumAccess = status
        guard status == .authorized || status == .limited else {
            notice = status == .restricted ? "系统限制了此设备向照片添加图片。仍可通过分享存储长图。" : "如需补存，请在系统设置中允许添加照片。"
            return
        }
        do {
            let updated = try await CaptureOutput.saveLocalImage(entry.id)
            savedEntry = updated
            if updated.album != .saved { notice = updated.albumMessage ?? "保存状态待确认，请先在「照片」中查看。" }
        } catch { notice = error.localizedDescription }
    }
}

/**
 读取原始 PNG 的文件长度，列表和预览以相同单位呈现，适用于旧记录。
 */
struct CaptureImageInfo: View {
    let entry: CaptureSession
    var includesFormat = false
    // 从文件元数据读取，避免为了显示大小而解码原图。
    @State private var size: String?

    var body: some View {
        Text(verbatim: ["\(entry.width) × \(entry.height)", size, includesFormat ? "PNG" : nil]
            .compactMap { $0 }.joined(separator: " · "))
            .task(id: entry.id) {
                do {
                    let values = try entry.imageURL().resourceValues(forKeys: [.fileSizeKey])
                    size = values.fileSize.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
                } catch {
                    size = "大小未知"
                    CaptureSession.log.error("读取 PNG 大小失败：\(error.localizedDescription, privacy: .public)")
                }
            }
    }
}
