import CoreImage
import ReplayKit

/**
 系统提供屏幕视频帧时，按时间取样并写入本机共享空间。
 */
final class SampleHandler: RPBroadcastSampleHandler {
    // ReplayKit 串行调用这些回调，仅在一次广播期间持有下列状态。
    private var session: CaptureSession?
    private var folder: URL?
    // 上一帧写盘时间与图像，供诊断和完全相同帧的去重使用。
    private var lastTime: Double?
    private var lastJPEG: Data?
    // 每次广播单独计算编码节奏。
    private var cadence = FrameSampling()
    // 独立串行队列仅排队磁盘 URL，同一时间只解码和匹配一帧。
    private let scanQueue = DispatchQueue(label: "com.jieye.ScrollStitch.frameMatch", qos: .userInitiated)
    // 扫描器和预匹配错误仅在 scanQueue 内访问。
    private var scan = Stitcher.Scan()
    private var scanError: Error?
    // ReplayKit 的串行回调负责更新真实落盘帧数和采样间隔。
    private var sampling = CaptureSession.Sampling()
    private var bytesWritten = 0
    // 在后台扩展里用 CPU 处理采样帧，避免依赖前台 GPU 使用权。
    private let context = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        do {
            // 系统一次只运行一个录屏广播，旧的录制标记表示上次扩展被中断。
            for var old in try CaptureSession.list() where old.status == .recording {
                old.partial = true
                old.status = .ready
                old.message = "上次采集中断，已尝试恢复连续滚动的部分。"
                try old.write()
            }
            let entry = CaptureSession(id: UUID(), date: .now, status: .recording)
            let frames = try entry.framesURL()
            try FileManager.default.createDirectory(at: frames, withIntermediateDirectories: true)
            try entry.write()
            scanQueue.sync {
                scan = Stitcher.Scan()
                scanError = nil
            }
            folder = frames
            session = entry
            sampling = CaptureSession.Sampling()
            bytesWritten = 0
            lastTime = nil
            lastJPEG = nil
            cadence = FrameSampling()
        } catch { fail(error) }
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video, let folder, session != nil,
              let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        guard cadence.accept(time) else { return }
        do {
            try autoreleasepool {
                let orientation = CMGetAttachment(sampleBuffer, key: RPVideoSampleOrientationKey as CFString,
                                                  attachmentModeOut: nil) as? NSNumber
                var image = CIImage(cvPixelBuffer: buffer).oriented(forExifOrientation: orientation?.int32Value ?? 1)
                let factor = min(1, 2400 / max(image.extent.width, image.extent.height))
                if factor < 1 { image = image.transformed(by: CGAffineTransform(scaleX: factor, y: factor)) }
                // 每帧单独落盘，录制期间无需在扩展内分配完整长图。
                guard let data = context.jpegRepresentation(of: image, colorSpace: colorSpace, options: [
                    kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.90
                ]) else { throw CaptureError.image }
                guard data != lastJPEG else { return }
                // 提高采样密度后仍支持约三分钟的连续变化画面；磁盘以实际字节数限额。
                guard sampling.frames < 3_600, bytesWritten + data.count <= 250_000_000 else { throw CaptureError.limit }
                let url = folder.appendingPathComponent(String(format: "%06d.jpg", sampling.frames))
                try data.write(to: url, options: .atomic)
                sampling.record(at: time, previous: lastTime)
                lastTime = time
                lastJPEG = data
                bytesWritten += data.count
                scanQueue.async { [self] in
                    guard scanError == nil else { return }
                    do { try scan.append(url) }
                    catch { scanError = error }
                }
            }
        } catch { fail(error) }
    }

    override func broadcastFinished() {
        deliver(error: nil)
    }

    private func fail(_ error: Error) {
        deliver(error: error)
        finishBroadcastWithError(error)
    }

    private func deliver(error: Error?) {
        guard var entry = session else { return }
        session = nil
        folder = nil
        lastJPEG = nil
        context.clearCaches()
        // 确认队列已读完文件再发布 ready，防止前台恢复任务抢先清理原帧。
        let scanned: Stitcher.Scan? = scanQueue.sync {
            if let scanError {
                CaptureSession.log.error("预匹配失败，将从落盘帧重新扫描：\(scanError.localizedDescription, privacy: .public)")
                return nil
            }
            return scan
        }
        entry.partial = error != nil
        entry.sampling = sampling
        entry.status = error != nil && sampling.frames < 2 ? .failed : .ready
        entry.message = error?.localizedDescription
        do { try entry.write() }
        catch { Self.report(error); return }
        if entry.status == .failed { entry.clearFrames() }
        // ReplayKit 可在回调返回后终止扩展。等写盘和相册事务结束，再交还广播。
        let finished = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            defer { finished.signal() }
            do {
                if entry.status == .ready {
                    try await CaptureOutput.finish(entry.id, scan: scanned)
                } else { await CaptureFeedback.report(entry) }
            } catch {
                Self.report(error)
                await CaptureFeedback.failure(entry.id, detail: error.localizedDescription)
            }
        }
        finished.wait()
    }

    private static func report(_ error: Error) {
        CaptureSession.log.error("写入采集状态失败：\(error.localizedDescription, privacy: .public)")
    }
}
