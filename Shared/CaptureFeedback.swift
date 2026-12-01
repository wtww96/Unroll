import Foundation
import UserNotifications

/**
 采集结束后，通过本地文字通知告知生成与相册保存结果。
 */
enum CaptureFeedback {
    static func report(_ entry: CaptureSession) async {
        switch entry.status {
        case .complete where entry.isPartial:
            let inPhotos = entry.album == .saved
            await post(entry.id, title: inPhotos ? "已保存部分长图" : "已生成部分长图",
                       detail: inPhotos ? "本次仅截取了部分内容，可在「照片」中查看。" : "本次仅截取了部分内容，可在 Unroll 中查看。")
        case .complete where entry.album == .saved:
            await post(entry.id, title: "已保存到相册", detail: "可在系统「照片」中查看长图。")
        case .complete:
            await post(entry.id, title: "长图已留在 Unroll", detail: entry.albumMessage ?? "可在「最近截屏」中查看。")
        case .failed:
            await failure(entry.id, detail: entry.message ?? "请在同一页面缓慢向下滚动后再试。")
        case .ready, .recording:
            break
        }
    }

    static func failure(_ id: UUID, detail: String) async {
        await post(id, title: "未生成长图", detail: detail)
    }

    private static func post(_ id: UUID, title: String, detail: String) async {
        let center = UNUserNotificationCenter.current()
        let authorization = await center.notificationSettings().authorizationStatus
        guard [.authorized, .provisional, .ephemeral].contains(authorization) else { return }
        let note = UNMutableNotificationContent()
        note.title = title
        note.body = detail
        note.threadIdentifier = id.uuidString
        do {
            try await center.add(.init(identifier: id.uuidString, content: note, trigger: nil))
        } catch { CaptureSession.log.error("截屏通知失败：\(error.localizedDescription, privacy: .public)") }
    }
}
