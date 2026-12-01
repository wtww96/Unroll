import SwiftUI

/**
 发现扩展交付的录屏帧，逐次生成并管理本机长图。
 */
@Observable @MainActor
final class CaptureLibrary {
    private(set) var entries = [CaptureSession]()
    // 同一时间只处理一次采集，前后台切换时仍由同一任务持有。
    private(set) var working: UUID?
    var errorText: String?

    func refresh(keeping visibleID: UUID? = nil) async {
        guard working == nil, errorText == nil else { return }
        do {
            let all = try CaptureSession.recent(keeping: visibleID)
            if all != entries { entries = all }
            guard let next = all.last(where: { $0.status == .ready }) else { return }
            working = next.id
            defer { working = nil }
            try await CaptureOutput.finish(next.id)
            entries = try CaptureSession.recent(keeping: visibleID)
        } catch { errorText = error.localizedDescription }
    }

    func retry(_ failed: CaptureSession) async {
        guard failed.status == .failed else { return }
        do {
            var entry = failed
            entry.status = .ready
            entry.message = nil
            try entry.write()
            await refresh()
        } catch { errorText = error.localizedDescription }
    }

    func remove(_ entry: CaptureSession) {
        guard entry.isFinished else { return }
        do {
            try FileManager.default.removeItem(at: entry.directory())
            entries.removeAll { $0.id == entry.id }
        } catch { errorText = error.localizedDescription }
    }

    func clearFinished() {
        for entry in entries where entry.isFinished {
            remove(entry)
            if errorText != nil { break }
        }
    }
}
