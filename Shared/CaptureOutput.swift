import Foundation
import Photos

/**
 完成一条已交付的采集，序列化广播扩展、控件与前台恢复任务对同一张图片的写入。
 */
enum CaptureOutput {
    static func finish(_ id: UUID, scan: Stitcher.Scan? = nil) async throws {
        let entry = try await Task.detached(priority: .userInitiated) {
            try withSession(id, accepting: { $0.status == .ready }) { entry in
                if entry.album == .saving {
                    entry.album = .uncertain
                    entry.albumMessage = "上次保存时中断，请先在系统「照片」中确认是否已有这张长图。"
                    entry.status = .complete
                    try entry.write()
                    entry.clearFrames()
                    return
                }
                var workingScan = scan ?? Stitcher.Scan()
                do {
                    let output = try entry.imageURL()
                    if scan == nil {
                        let frames = try FileManager.default.contentsOfDirectory(at: entry.framesURL(), includingPropertiesForKeys: nil)
                            .filter { $0.pathExtension == "jpg" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
                        for frame in frames { try workingScan.append(frame) }
                    }
                    let result = try workingScan.finish(to: output)
                    entry.matchDiagnostics = nil
                    entry.width = result.width
                    entry.height = result.height
                    entry.partial = result.segments > 1 || entry.isPartial
                    if result.segments > 1 {
                        entry.message = [entry.message, "检测到分开的滚动区间，已保留连续滚动距离最长的一段。"].compactMap { $0 }.joined(separator: " ")
                    }
                } catch {
                    entry.status = .failed
                    entry.matchDiagnostics = workingScan.diagnostics
                    let detail = (error as? CaptureError) == .noScroll
                        ? workingScan.diagnostics.failureReason : error.localizedDescription
                    entry.message = [entry.message, detail].compactMap { $0 }.joined(separator: " ")
                    try entry.write()
                    if (error as? CaptureError) == .noScroll { entry.clearFrames() }
                    return
                }
                try save(&entry)
                entry.clearFrames()
            }
        }.value
        if let entry { await CaptureFeedback.report(entry) }
    }

    static func saveLocalImage(_ id: UUID) async throws -> CaptureSession {
        try await Task.detached(priority: .userInitiated) {
            if let updated = try withSession(id, accepting: { $0.canSaveToAlbum }, update: { try save(&$0) }) {
                return updated
            }
            return try CaptureSession.read(id)
        }.value
    }

    private static func save(_ entry: inout CaptureSession) throws {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if status == .authorized || status == .limited {
            let url = try entry.imageURL()
            entry.status = .ready
            entry.album = .saving
            try entry.write()
            do {
                try PHPhotoLibrary.shared().performChangesAndWait {
                    PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: url, options: nil)
                }
                entry.album = .saved
                entry.albumMessage = nil
            } catch {
                entry.album = .local
                entry.albumMessage = "存入相册失败：" + error.localizedDescription
            }
        } else {
            entry.album = .local
            entry.albumMessage = "长图仅在 Unroll 中保留 7 天。允许添加照片后可补存。"
        }
        entry.status = .complete
        try entry.write()
    }

    private static func withSession(_ id: UUID, accepting: (CaptureSession) -> Bool, update: (inout CaptureSession) throws -> Void) throws -> CaptureSession? {
        let path = try CaptureSession.root().appendingPathComponent(id.uuidString).appendingPathComponent("output.lock").path
        let fd = open(path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK { return nil }
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
        var entry = try CaptureSession.read(id)
        guard accepting(entry) else { return nil }
        try update(&entry)
        return entry
    }
}
