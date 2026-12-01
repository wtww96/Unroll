import Foundation

/**
 采集、识别或导出失败时可直接展示给用户的原因。
 */
enum CaptureError: LocalizedError, Equatable {
    case image, group, noScroll, limit, tooLong
    var errorDescription: String? {
        switch self {
        case .image: "无法读取或写入图像，请检查可用空间后重试。"
        case .group: "无法打开共享空间。请检查两个目标的 App Group 与签名配置。"
        case .noScroll: "未识别到连续滚动。请在同一页面缓慢向下滑动，让文字或图案保持可见。"
        case .limit: "这次采集已达到上限。请将较长的页面分段采集。"
        case .tooLong: "长图超出单张 PNG 的处理范围，请分段采集。"
        }
    }
}
