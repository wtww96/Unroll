import Foundation
import CoreGraphics
import ImageIO
import zlib

/**
 在相邻的录屏帧之间寻找连续滚动区间，并将图像逐条写入同一画布。
 */
enum Stitcher {
    /**
     只保留磁盘引用和行特征，避免同时解码整段录屏。
     */
    private struct Frame {
        let url: URL
        let width: Int
        let profile: RowProfile
    }

    /**
     原图中应保留的半开纵向区间。
     */
    private struct Strip {
        let url: URL
        let top: Int
        var end: Int
    }

    /**
     同一个页面已确认连续的各段，以及最后一帧的匹配特征。
     */
    private struct Run {
        var strips: [Strip]
        var last: Frame
        var length: Int
        var growth: Int { length - last.profile.height }

        mutating func append(_ next: Frame, at seam: Alignment) {
            strips[strips.count - 1].end = seam.upperEnd
            strips.append(Strip(url: next.url, top: seam.lowerStart, end: next.profile.height))
            length += seam.advance
            last = next
        }
    }

    /**
     输出文件实际的像素尺寸及录屏中可独立识别的区间数量。
     */
    struct Result {
        let width: Int
        let height: Int
        let segments: Int
    }

    /**
     汇总实际参与匹配的帧和候选帧对的拒绝原因，只保留计数。
     */
    struct Diagnostics: Codable, Equatable {
        // 已交给扫描器的帧数，包括随后被筛掉的画面。
        var frames = 0
        // 顶部系统展开动画命中的帧数。
        var excluded = 0
        // 按匹配阶段累计；同一帧可能与多个候选帧比较。
        var rejections = [String: Int]()

        var failureReason: String {
            if frames < 2 { return "只收到\(frames)帧可处理画面，无法比较滚动。" }
            if frames - excluded < 2 { return "排除系统浮层后，可用于对比的画面不足两帧。" }
            let stages = ScrollAlignment.Rejection.allCases.filter { rejections[$0.rawValue] != nil }
            guard let most = stages.max(by: { rejections[$0.rawValue, default: 0] < rejections[$1.rawValue, default: 0] })
            else { return CaptureError.noScroll.localizedDescription }
            return "未找到连续滚动区间。最常见的原因：\(most.explanation)。"
        }
    }

    static func read(_ url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw CaptureError.image }
        return image
    }

    static func render(frames: [URL], to output: URL) throws -> Result {
        var scan = Scan()
        for url in frames { try scan.append(url) }
        return try scan.finish(to: output)
    }

    /**
     录屏时逐帧完成匹配，结束广播只需输出已选中的连续区间。
     */
    struct Scan {
        // 随采集发布的本机诊断，不记录页面内容。
        private(set) var diagnostics = Diagnostics()
        private var current: Run?
        private var best: Run?
        // 短暂保留候选帧，以便识别新的连续滚动区间。
        private var recent = [Frame]()
        private var segments = 0

        mutating func append(_ url: URL) throws {
            try Task.checkCancellation()
            diagnostics.frames += 1
            let frame = try autoreleasepool {
                let image = try read(url)
                return Frame(url: url, width: image.width, profile: try RowProfile(image))
            }
            // 整帧跳过展开画面；首个有效滚动帧仍从第 0 行输出，保留时间、电量及紧凑岛。
            guard !frame.profile.hasExpandedIsland(width: frame.width) else { diagnostics.excluded += 1; return }
            if let last = current?.last,
               let seam = compare(last, frame, after: current?.strips.last?.top ?? 0) {
                current?.append(frame, at: seam)
                recent.removeAll(keepingCapacity: true)
            } else {
                // 多帧处在相同滚动位置时取最后一帧，避免采用系统动画尚未完全清晰的页头。
                var origin: (Frame, Alignment)?
                for earlier in recent {
                    guard let seam = compare(earlier, frame) else { continue }
                    if let origin, seam.advance != origin.1.advance { break }
                    origin = (earlier, seam)
                }
                if let (earlier, seam) = origin {
                    if let current, current.growth > (best?.growth ?? 0) { best = current }
                    current = Run(strips: [Strip(url: earlier.url, top: 0, end: earlier.profile.height)],
                                  last: earlier, length: earlier.profile.height)
                    current?.append(frame, at: seam)
                    segments += 1
                    recent.removeAll(keepingCapacity: true)
                }
                // 保留短暂候选窗口，支持缓慢起步和录屏开始时的系统界面切换。
                if current?.last.url != frame.url {
                    recent.append(frame)
                    if recent.count > 6 { recent.removeFirst() }
                }
            }
        }

        private mutating func compare(_ upper: Frame, _ lower: Frame, after start: Int = 0) -> Alignment? {
            let result: Swift.Result<Alignment, ScrollAlignment.Rejection> = upper.width == lower.width
                ? ScrollAlignment.match(upper.profile, lower.profile, after: start)
                : .failure(.dimensions)
            switch result {
            case .success(let seam): return seam
            case .failure(let reason):
                diagnostics.rejections[reason.rawValue, default: 0] += 1
                return nil
            }
        }

        func finish(to output: URL) throws -> Result {
            let longest = (current?.growth ?? 0) > (best?.growth ?? 0) ? current : best
            guard let longest else { throw CaptureError.noScroll }
            return try draw(longest, to: output, segments: segments)
        }
    }

    private static func draw(_ run: Run, to output: URL, segments: Int) throws -> Result {
        // 沿用单张长图的尺寸上限，超出时按比例缩小。
        let scale = min(1, 32000 / Double(run.length),
                        sqrt(24_000_000 / (Double(run.last.width) * Double(run.length))))
        let width = max(1, Int((Double(run.last.width) * scale).rounded(.down)))
        let height = max(1, Int((Double(run.length) * scale).rounded(.down)))
        let png = try PNGWriter(url: output, width: width, height: height)
        var consumed = 0
        for strip in run.strips {
            try Task.checkCancellation()
            let length = strip.end - strip.top
            let y0 = consumed * height / run.length
            consumed += length
            let rows = consumed * height / run.length - y0
            guard rows > 0 else { continue }
            try autoreleasepool {
                let image = try read(strip.url)
                guard let crop = image.cropping(to: CGRect(x: 0, y: strip.top, width: image.width, height: length))
                else { throw CaptureError.image }
                try png.append(crop, width: width, rows: rows)
            }
        }
        try png.finish()
        return Result(width: width, height: height, segments: segments)
    }
}

/**
 逐带写入 PNG，同一时刻只解码一帧，广播扩展无需分配整张长图的画布。
 */
private final class PNGWriter {
    private let file: FileHandle
    // 整张 PNG 的 IDAT 块共享一个 zlib 流。
    private var stream = z_stream()
    private let space = CGColorSpace(name: CGColorSpace.sRGB)!

    init(url: URL, width: Int, height: Int) throws {
        try Data([137, 80, 78, 71, 13, 10, 26, 10]).write(to: url)
        file = try FileHandle(forWritingTo: url)
        try file.seekToEnd()
        guard deflateInit_(&stream, Z_BEST_SPEED, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
        else { throw CaptureError.image }
        try chunk("IHDR", Self.word(width) + Self.word(height) + Data([8, 2, 0, 0, 0]))
        try chunk("sRGB", Data([0]))
    }

    deinit { deflateEnd(&stream) }

    private static func word(_ value: Int) -> Data {
        withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) }
    }

    private func chunk(_ type: String, _ data: Data) throws {
        let payload = Data(type.utf8) + data
        let checksum = payload.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count)) }
        try file.write(contentsOf: Self.word(data.count) + payload + Self.word(Int(checksum)))
    }

    func append(_ image: CGImage, width: Int, rows: Int) throws {
        for first in stride(from: 0, to: rows, by: 96) {
            try autoreleasepool {
                let count = min(96, rows - first)
                guard let band = CGContext(data: nil, width: width, height: count, bitsPerComponent: 8,
                                           bytesPerRow: width * 4, space: space,
                                           bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                      let pixels = band.data?.assumingMemoryBound(to: UInt8.self) else { throw CaptureError.image }
                band.interpolationQuality = .high
                band.draw(image, in: CGRect(x: 0, y: first + count - rows, width: width, height: rows))
                // PNG 的 Sub 过滤器按 RGB 通道编码与左侧像素的差值。
                let stride = width * 3 + 1
                var data = Data(count: count * stride)
                data.withUnsafeMutableBytes { raw in
                    let dst = raw.bindMemory(to: UInt8.self)
                    for y in 0..<count {
                        dst[y * stride] = 1
                        for x in 0..<width {
                            let source = pixels + (y * width + x) * 4
                            let index = y * stride + 1 + 3 * x
                            for c in 0..<3 { dst[index + c] = source[c] &- (x == 0 ? 0 : source[c - 4]) }
                        }
                    }
                }
                try compress(data, flush: Z_NO_FLUSH)
            }
        }
    }

    private func compress(_ data: Data, flush: Int32) throws {
        try data.withUnsafeBytes { raw in
            stream.next_in = UnsafeMutablePointer(mutating: raw.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(raw.count)
            defer { stream.next_in = nil }
            repeat {
                var output = Data(count: 64 * 1024)
                let result = output.withUnsafeMutableBytes { bytes in
                    stream.next_out = bytes.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(bytes.count)
                    return deflate(&stream, flush)
                }
                stream.next_out = nil
                guard result == Z_OK || result == Z_STREAM_END else { throw CaptureError.image }
                output.removeLast(Int(stream.avail_out))
                if !output.isEmpty { try chunk("IDAT", output) }
                if result == Z_STREAM_END || (flush != Z_FINISH && stream.avail_in == 0) { break }
            } while true
        }
    }

    func finish() throws {
        try compress(Data(), flush: Z_FINISH)
        try chunk("IEND", Data())
        try file.close()
    }
}
