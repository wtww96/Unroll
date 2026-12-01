import CoreGraphics
import Foundation

/**
 将一帧压缩成逐行的灰度特征，保留纵向像素精度。
 */
struct RowProfile {
    // 每行横向取样数。外侧两列在比较时略过，以避开滚动条。
    static let columns = 32
    let height: Int
    let pixels: [UInt8]

    init(_ image: CGImage) throws {
        let height = image.height
        self.height = height
        var bytes = [UInt8](repeating: 0, count: Self.columns * height)
        let rendered = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: Self.columns, height: height,
                                          bitsPerComponent: 8, bytesPerRow: Self.columns,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: Self.columns, height: height))
            return true
        }
        guard rendered else { throw CaptureError.image }
        pixels = bytes
    }

    /**
     从原始顶部像素识别展开的黑色胶囊。仅检查竖屏，避免把紧凑岛或整块深色导航栏当成展开动画。
     */
    func hasExpandedIsland(width: Int) -> Bool {
        guard height > width * 3 / 2 else { return false }
        // 系统胶囊上沿留有间距，两侧圆肩内收；紧凑岛不会同时覆盖这两列。
        let background = min(pixels[6], pixels[25])
        guard background >= 12 else { return false }
        let dark = min(36, Int(background) - 8)
        let step = max(1, width / 160)
        var top: Int?
        var lastBodyRow = 0
        for y in stride(from: width / 50, through: width / 5, by: step) {
            let row = y * Self.columns
            func value(_ x: Int) -> Int { Int(pixels[row + x]) }
            let hasMargins = value(0) > dark + 4 && value(31) > dark + 4
            let body = (9...22).reduce(0) { $0 + (value($1) <= dark ? 1 : 0) }
            if hasMargins && body >= 9 {
                if top == nil {
                    // 正文内的深色卡片不会从屏幕顶部的岛位置开始。
                    guard y <= width / 13 else { return false }
                    top = y
                }
                lastBodyRow = y
                // 缩放或模糊时侧边可能被图标打断，横向及纵向超出紧凑岛都能识别。
                let wide = value(6) <= dark && value(25) <= dark
                if wide && y - (top ?? y) >= width / 55 { return true }
                if y > width * 15 / 100 { return true }
            } else if top != nil && y - lastBodyRow > width / 45 {
                return false
            }
        }
        return false
    }

    @inline(__always)
    func distance(_ row: Int, from other: RowProfile, at otherRow: Int) -> Int {
        let a = row * Self.columns
        let b = otherRow * Self.columns
        var total = 0
        for x in 2..<30 {
            total += abs(Int(pixels[a + x]) - Int(other.pixels[b + x]))
        }
        return total / 28
    }

    func isTextured(_ row: Int) -> Bool {
        let a = row * Self.columns
        var lo: UInt8 = 255
        var hi: UInt8 = 0
        for x in 2..<30 {
            lo = min(lo, pixels[a + x])
            hi = max(hi, pixels[a + x])
        }
        return Int(hi) - Int(lo) > 14 || distance(row, from: self, at: max(0, row - 3)) > 5
    }
}

/**
 接缝两侧在各自原图中的纵坐标，均从顶部起算。
 */
struct Alignment {
    let upperEnd: Int
    let lowerStart: Int
    var advance: Int { upperEnd - lowerStart }
}

/**
 用已移动的正文估算纵向位移，在对应的正文行上切开两帧。
 */
enum ScrollAlignment {
    /**
     通过正文一致性检查的位移及其灰度误差。
     */
    private struct Candidate {
        let offset: Int
        let score: Double
    }

    /**
     记录一次候选帧比较停在哪个判定阶段，供本次采集结束时汇总。
     */
    enum Rejection: String, Error, CaseIterable {
        case dimensions, insufficientFeatures, noOverlap, ambiguous, localMotion, noSeam

        var explanation: String {
            switch self {
            case .dimensions: "画面尺寸不一致或有效高度不足"
            case .insufficientFeatures: "可辨认且发生移动的内容太少"
            case .noOverlap: "两帧没有找到一致的重叠内容"
            case .ambiguous: "多个滚动距离都能匹配，无法确定接缝"
            case .localMotion: "移动只集中在画面局部"
            case .noSeam: "重叠区域没有可用的连续接缝"
            }
        }
    }

    static func match(_ upper: RowProfile, _ lower: RowProfile, after start: Int = 0) -> Result<Alignment, Rejection> {
        let h = upper.height
        guard h == lower.height, h >= 64 else { return .failure(.dimensions) }
        // 固定导航栏、同色背景和静止帧不能作为滚动证据。
        var end = h * 15 / 16
        let step = max(2, h / 120)
        // 每个高度区间最多投一票。优先原采样行，遇到留白时在区间内找可辨认的移动行。
        var anchors = stride(from: h / 16, to: end, by: step).compactMap { top in
            (top..<min(top + step, end)).first { y in
                lower.isTextured(y) && lower.distance(y, from: upper, at: y) >= 4
            }
        }
        guard anchors.count >= 5 else { return .failure(.insufficientFeatures) }
        var candidates = [Candidate]()
        for offset in 1...(h * 7 / 10) {
            var count = 0
            var hits = 0
            var error = 0
            var first = h
            var last = 0
            for y in anchors {
                if y + offset >= h * 15 / 16 { break }
                let difference = upper.distance(y + offset, from: lower, at: y)
                error += min(difference, 28)
                count += 1
                if difference <= 9 {
                    hits += 1
                    first = min(first, y)
                    last = y
                }
            }
            guard hits >= 5, hits * 4 >= count * 3, last - first >= h / 12 else { continue }
            let score = Double(error) / Double(count)
            if score <= 7 { candidates.append(Candidate(offset: offset, score: score)) }
        }
        // 普通匹配没有可靠候选时才检查大位移。静止的固定栏属于外壳，不能算作正文重叠。
        if candidates.isEmpty {
            let begin = (0..<h).first { upper.distance($0, from: lower, at: $0) >= 5 }
            let last = (0..<h).reversed().first { upper.distance($0, from: lower, at: $0) >= 5 }
            guard let begin, let last else { return .failure(.noOverlap) }
            end = last + 1
            let minOffset = h * 7 / 10 + 1
            let maxOffset = end - begin - max(20, h / 16)
            guard minOffset <= maxOffset else { return .failure(.noOverlap) }
            // 只有画面上方还可能与前一帧底部相接。在较窄的正文重叠带内更密集地取证。
            anchors = stride(from: begin, to: end - minOffset, by: max(1, h / 320)).filter { y in
                lower.isTextured(y) && lower.distance(y, from: upper, at: y) >= 5
            }
            for offset in minOffset...maxOffset {
                var count = 0, hits = 0, error = 0
                var firstHit = end, lastHit = 0
                for y in anchors {
                    if y + offset >= end { break }
                    let difference = upper.distance(y + offset, from: lower, at: y)
                    count += 1
                    error += min(difference, 28)
                    if difference <= 6 {
                        hits += 1
                        firstHit = min(firstHit, y)
                        lastHit = y
                    }
                }
                let overlap = end - begin - offset
                guard hits >= 8, hits * 10 >= count * 9, lastHit - firstHit >= overlap / 2 else { continue }
                let score = Double(error) / Double(count)
                if score <= 4 { candidates.append(Candidate(offset: offset, score: score)) }
            }
        }
        guard let best = candidates.min(by: { $0.score < $1.score }) else { return .failure(.noOverlap) }
        // 周期列表可能有多个同样好的位移，保留疑点比跳过一整行内容更安全。
        if candidates.contains(where: { abs($0.offset - best.offset) > max(4, h / 320) && $0.score < best.score + 1.25 }) {
            return .failure(.ambiguous)
        }
        let d = best.offset
        // 控制中心展开时，运营商文字和按钮也会一起移动。只有相隔较远的正文行
        // 都比原位置更吻合，才使用这个位移；分母取两帧仍可对照的重叠高度。
        let moving = anchors.filter { y in
            guard y + d < end else { return false }
            let aligned = upper.distance(y + d, from: lower, at: y)
            return aligned <= 9 && aligned + 3 < upper.distance(y, from: lower, at: y)
        }
        guard let first = moving.first, let last = moving.last, last - first >= (h - d) / 3 else { return .failure(.localMotion) }
        let preferred = (h - d) / 2
        let eligible = anchors.filter { y in
            guard y + d > start, y + d + 2 < h, y >= 2 else { return false }
            return (-2...2).allSatisfy { upper.distance(y + d + $0, from: lower, at: y + $0) <= 9 }
        }
        guard let seam = eligible.min(by: { abs($0 - preferred) < abs($1 - preferred) }) else { return .failure(.noSeam) }
        return .success(Alignment(upperEnd: seam + d, lowerStart: seam))
    }
}
