import SwiftUI
import ImageIO
import UniformTypeIdentifiers

/**
 以适合屏宽的比例浏览长图，双击按触点缩放，双指缩放交给系统滚动视图。
 */
struct ZoomPreview: UIViewRepresentable {
    let image: CGImage

    func makeUIView(context: Context) -> ImageScroller { ImageScroller(image: image) }
    func updateUIView(_ uiView: ImageScroller, context: Context) {}
}

/**
 管理 UIImageView 的缩放范围和双击手势，仅在视口宽度变化时重新适配。
 */
final class ImageScroller: UIScrollView, UIScrollViewDelegate {
    // 以原图坐标承载全部内容，缩放由 UIScrollView 驱动。
    private let page: UIImageView
    private var fittedWidth: CGFloat = 0

    init(image: CGImage) {
        page = UIImageView(image: UIImage(cgImage: image))
        super.init(frame: .zero)
        delegate = self
        contentInsetAdjustmentBehavior = .never
        addSubview(page)
        contentSize = page.bounds.size
        page.isAccessibilityElement = true
        page.accessibilityLabel = "滚动长截图"
        let tap = UITapGestureRecognizer(target: self, action: #selector(doubleTap(_:)))
        tap.numberOfTapsRequired = 2
        addGestureRecognizer(tap)
    }
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, fittedWidth != bounds.width else { return }
        fittedWidth = bounds.width
        let fit = max(1, bounds.width - 24) / page.bounds.width
        maximumZoomScale = max(1, fit * 4)
        minimumZoomScale = fit
        setZoomScale(fit, animated: false)
        contentInset = UIEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        contentOffset = CGPoint(x: -12, y: -10)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { page }

    @objc private func doubleTap(_ tap: UITapGestureRecognizer) {
        if zoomScale > minimumZoomScale * 1.01 {
            setZoomScale(minimumZoomScale, animated: true)
            return
        }
        let target = min(maximumZoomScale, minimumZoomScale * 2.5)
        let point = tap.location(in: page)
        let size = CGSize(width: bounds.width / target, height: bounds.height / target)
        zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                        width: size.width, height: size.height), animated: true)
    }
}

/**
 展示上下裁切边界，从原始 PNG 导出临时副本，关闭分享后清理副本。
 */
struct CropSheet: View {
    let preview: CGImage
    let source: URL
    @Environment(\.dismiss) private var dismiss
    // 两条边界均为原图高度的比例，纵横屏共用同一选区。
    @State private var top: CGFloat = 0
    @State private var bottom: CGFloat = 1
    @State private var export: Export?
    @State private var busy = false
    @State private var errorText: String?

    /**
     一次分享对应一个独立的临时目录。
     */
    private struct Export: Identifiable {
        let url: URL
        var id: URL { url }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Text("拖动上下边缘，选出要分享的部分。").font(.subheadline)
                GeometryReader { area in
                    let scale = min(area.size.width / CGFloat(preview.width), area.size.height / CGFloat(preview.height))
                    let width = CGFloat(preview.width) * scale
                    let height = CGFloat(preview.height) * scale
                    ZStack(alignment: .top) {
                        Image(decorative: preview, scale: 1).resizable()
                            .frame(width: width, height: height)
                        Rectangle().fill(.black.opacity(0.55)).frame(width: width, height: top * height)
                        Rectangle().fill(.black.opacity(0.55)).frame(width: width, height: (1 - bottom) * height)
                            .offset(y: bottom * height)
                        edge(isTop: true, width: width, height: height)
                        edge(isTop: false, width: width, height: height)
                    }
                    .frame(width: max(100, width), height: height)
                    .coordinateSpace(name: "crop-area")
                    .position(x: area.size.width / 2, y: area.size.height / 2)
                }
                .padding(.vertical, 22)
                Button {
                    Task { await exportSelection() }
                } label: {
                    Label(busy ? "正在生成副本…" : "分享裁切副本", systemImage: "square.and.arrow.up")
                }.buttonStyle(ActionStyle()).disabled(busy || (top == 0 && bottom == 1))
            }.padding(16).background(Ink.paper)
                .navigationTitle("裁切长图").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() }.disabled(busy) } }
        }
        .interactiveDismissDisabled(busy)
        .sheet(item: $export) { file in
            CroppedShare(url: file.url)
                .onDisappear {
                    do { try FileManager.default.removeItem(at: file.url.deletingLastPathComponent()) }
                    catch { CaptureSession.log.error("清理裁切副本失败：\(error.localizedDescription, privacy: .public)") }
                }
        }
        .alert("无法分享裁切副本", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("好") {}
        } message: { Text(errorText ?? "") }
    }

    private func edge(isTop: Bool, width: CGFloat, height: CGFloat) -> some View {
        let fraction = isTop ? top : bottom
        return ZStack {
            Rectangle().fill(Ink.green).frame(height: 2)
            Capsule().fill(Ink.green).frame(width: 46, height: 16)
                .overlay(Capsule().fill(.white).frame(width: 22, height: 2))
        }
        .frame(width: max(100, width), height: 44).contentShape(Rectangle())
        .position(x: max(100, width) / 2, y: fraction * height)
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("crop-area")).onChanged { value in
            setEdge(isTop: isTop, to: value.location.y / height)
        })
        .accessibilityElement().accessibilityLabel(isTop ? "上边缘" : "下边缘")
        .accessibilityValue("\(Int((fraction * 100).rounded()))%")
        .accessibilityAdjustableAction { direction in
            setEdge(isTop: isTop, to: fraction + (direction == .increment ? 0.01 : -0.01))
        }
    }

    private func setEdge(isTop: Bool, to fraction: CGFloat) {
        let row = 1 / CGFloat(preview.height)
        if isTop { top = max(0, min(fraction, bottom - row)) }
        else { bottom = min(1, max(fraction, top + row)) }
    }

    @MainActor private func exportSelection() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let range = top..<bottom
            let url = try await Task.detached(priority: .userInitiated) { [source] in
                try Self.writeCopy(from: source, range: range)
            }.value
            export = Export(url: url)
        } catch { errorText = error.localizedDescription }
    }

    nonisolated static func writeCopy(from source: URL, range: Range<CGFloat>) throws -> URL {
        let image = try Stitcher.read(source)
        let y = Int(floor(range.lowerBound * CGFloat(image.height)))
        let end = Int(ceil(range.upperBound * CGFloat(image.height)))
        guard let crop = image.cropping(to: CGRect(x: 0, y: y, width: image.width, height: end - y)) else { throw CaptureError.image }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let url = directory.appendingPathComponent("长截图-裁切.png")
        do {
            guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw CaptureError.image }
            CGImageDestinationAddImage(dest, crop, nil)
            guard CGImageDestinationFinalize(dest) else { throw CaptureError.image }
            return url
        } catch {
            do { try FileManager.default.removeItem(at: directory) }
            catch { CaptureSession.log.error("清理未完成的副本失败：\(error.localizedDescription, privacy: .public)") }
            throw error
        }
    }
}

/**
 将裁切后的 PNG 文件交给系统分享面板。
 */
private struct CroppedShare: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
