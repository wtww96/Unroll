import Foundation
import ImageIO
import OSLog

/**
 扩展与主程序共享的本次采集状态，完成标记通过原子写入发布。
 */
struct CaptureSession: Codable, Identifiable, Equatable {
    /**
     采集端交付帧后，由取得该会话处理权的进程发布最终结果。
     */
    enum Status: String, Codable {
        case recording, ready, complete, failed
    }

    // 两个 target 通过同一个构建变量配置 App Group。
    static var group: String { Bundle.main.object(forInfoDictionaryKey: "CaptureAppGroup") as? String ?? "" }
    static let log = Logger(subsystem: "ScrollStitch", category: "capture")

    let id: UUID
    let date: Date
    var status: Status
    // 采集或合成的结果说明，包括无法连起来的页面区间。
    var message: String?
    // 新记录标记已知的截断；旧记录从当时写入的提示恢复。
    var partial: Bool?
    var isPartial: Bool {
        partial ?? (message?.contains("已保留连续滚动距离最长的一段") == true
            || message?.contains("上次采集中断") == true || message?.contains("这次采集已达到上限") == true)
    }
    var width = 0
    var height = 0

    // nil 兼容仅在本机保存的旧记录，saving 是写入系统相册前的持久检查点。
    var album: Album?
    // 相册拒绝或写入错误单独呈现，生成的长图仍可查看。
    var albumMessage: String?
    // 真机写入的采集统计，旧记录和模拟器记录可能没有计时信息。
    var sampling: Sampling?
    // 生成失败时保留的扫描阶段统计，和本机记录一起按七天规则清理。
    var matchDiagnostics: Stitcher.Diagnostics?

    /**
     保存实际落盘帧数及有效时间间隔，按视频的呈现时间计算。
     */
    struct Sampling: Codable, Equatable {
        var frames = 0
        // 有效的相邻采样间隔个数及其累计秒数，用于计算平均间隔。
        var intervals = 0
        var totalInterval = 0.0
        // 相邻已落盘帧之间的最长间隔，单位为秒。
        var maxInterval = 0.0

        mutating func record(at time: Double, previous: Double?) {
            frames += 1
            guard let previous, time.isFinite, previous.isFinite, time >= previous else { return }
            let gap = time - previous
            intervals += 1
            totalInterval += gap
            maxInterval = max(maxInterval, gap)
        }
    }

    /**
     记录同一次长图的相册写入结果。
     */
    enum Album: String, Codable { case saving, saved, local, uncertain }

    // 旧版本曾把保存中断归为 local，不能对这种记录自动重写照片。
    var canSaveToAlbum: Bool {
        status == .complete && album == .local && albumMessage?.contains("上次保存时中断") != true
    }

    static func read(_ id: UUID) throws -> Self {
        let file = try root().appendingPathComponent(id.uuidString).appendingPathComponent("session.json")
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
    }

    static func root() throws -> URL {
        guard !group.isEmpty, let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        else { throw CaptureError.group }
        return container.appendingPathComponent("Captures", isDirectory: true)
    }

    // 已结束的采集允许查看结果或删除，待处理及录制中的文件仍有调用方使用。
    var isFinished: Bool { status == .complete || status == .failed }

    func directory() throws -> URL { try Self.root().appendingPathComponent(id.uuidString, isDirectory: true) }

    func framesURL() throws -> URL { try directory().appendingPathComponent("frames", isDirectory: true) }

    func imageURL() throws -> URL { try directory().appendingPathComponent("长截图.png") }

    func write() throws {
        let url = try directory().appendingPathComponent("session.json")
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    /**
     扩展读取全部会话以恢复中断的采集。主页刷新时另外执行七天保留规则。
     */
    static func list() throws -> [Self] {
        try list(in: root(), since: nil, keeping: nil)
    }

    static func recent(keeping visibleID: UUID?) throws -> [Self] {
        try list(in: root(), since: Date.now.addingTimeInterval(-7 * 24 * 60 * 60), keeping: visibleID)
    }

    static func list(in root: URL, since cutoff: Date?, keeping visibleID: UUID?) throws -> [Self] {
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        return try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).compactMap { folder in
            let url = folder.appendingPathComponent("session.json")
            guard UUID(uuidString: folder.lastPathComponent) != nil, manager.fileExists(atPath: url.path) else { return nil }
            do {
                let entry = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
                if let cutoff, entry.date < cutoff {
                    // 预览或分享正在使用的文件，关闭后再清理。录制中的目录由采集端持有。
                    if entry.status != .recording, entry.id != visibleID {
                        try manager.removeItem(at: folder)
                    }
                    return nil
                }
                return entry
            } catch CocoaError.fileReadNoSuchFile {
                // 另一进程可能在枚举目录之后清理了这次采集。
                return nil
            }
        }.sorted { $0.date > $1.date }
    }

    func clearFrames() {
        do {
            let url = try framesURL()
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        } catch {
            Self.log.error("清理已处理的采集帧失败：\(error.localizedDescription, privacy: .public)")
        }
    }
}

extension CaptureSession {
    /**
     在后台按目标尺寸解码本机原图，列表与详情使用各自的像素上限。
     */
    nonisolated func loadPreview(maxPixelSize: Int) async throws -> CGImage {
        try Task.checkCancellation()
        let url = try imageURL()
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
              ] as CFDictionary) else { throw CaptureError.image }
        return image
    }
}
