// 本机像素回归。夹具来自一份连续正文，头尾工具栏固定在视口内。
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: folder) }
let width = 192
let height = 352
let top = 49
let bottom = 38

func content(_ x: Int, _ y: Int, _ seed: Int) -> UInt8 {
    var v = UInt32(truncatingIfNeeded: (x / 7) * 13849 + (y / 3 + seed) * 37123)
    v = (v ^ (v >> 13)) &* 0x45d9f3b
    return UInt8(truncatingIfNeeded: v >> 15)
}

func pixels(_ offset: Int, _ fullHeight: Int, seed: Int = 0) -> [UInt8] {
    (0..<fullHeight).flatMap { y in
        (0..<width).map { x in
            if y < top { return UInt8(20 + x % 5) }
            if y >= fullHeight - bottom { return UInt8(200 + x % 8) }
            return content(x, y - top + offset, seed)
        }
    }
}

func imageFile(_ bytes: [UInt8], _ name: String, _ h: Int = height) -> URL {
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    let image = CGImage(width: width, height: h, bitsPerComponent: 8, bitsPerPixel: 8,
                        bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [],
                        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let url = folder.appendingPathComponent(name)
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    precondition(CGImageDestinationFinalize(dest))
    return url
}

func rgba(_ image: CGImage) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    bytes.withUnsafeMutableBytes { buffer in
        let ctx = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                            bitsPerComponent: 8, bytesPerRow: image.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return bytes
}

let offsets = [0, 0, 55, 119, 119, 94, 178, 231]
let frames = offsets.enumerated().map { imageFile(pixels($0.element, height), "frame-\($0.offset).png") }
let overlay = imageFile([UInt8](repeating: 25, count: width * height), "overlay.png")
let output = folder.appendingPathComponent("out.png")
let result = try Stitcher.render(frames: [overlay] + frames + [overlay], to: output)
precondition(result.width == width && result.height == height + offsets.last! && result.segments == 1)
let reference = imageFile(pixels(0, result.height), "reference.png", result.height)
let actual = try rgba(Stitcher.read(output))
let expected = try rgba(Stitcher.read(reference))
precondition(actual == expected, "长图有重复、缺行或方向错误")
print("PASS  固定头尾、停顿、轻微回滑、首尾系统遮罩：整张 PNG 与连续正文逐像素相同")

// 同一条 60 Hz 轨迹重放旧采样节奏与真机当前节奏，关键跳跃为 352 高视口中的 273 行。
let flingOffsets = [0, 45, 318, 363]
var oldFrames = [URL](), newFrames = [URL]()
var oldTime: Double?
var cadence = FrameSampling()
for tick in 0...24 {
    let section = min(2, tick / 8)
    let offset = flingOffsets[section] + (flingOffsets[section + 1] - flingOffsets[section]) * (tick - section * 8) / 8
    let time = Double(tick) / 60
    let url = imageFile(pixels(offset, height), "fling-\(tick).png")
    if oldTime.map({ time - $0 >= 0.12 }) ?? true {
        oldTime = time
        oldFrames.append(url)
    }
    if cadence.accept(time) { newFrames.append(url) }
}
let truncated = try Stitcher.render(frames: oldFrames, to: output)
precondition(oldFrames.count == 4 && truncated.height == 397 && truncated.segments == 2)
let recovered = try Stitcher.render(frames: newFrames, to: output)
let flingReference = try rgba(Stitcher.read(imageFile(pixels(0, 715), "fling-reference.png", 715)))
let recoveredPixels = try rgba(Stitcher.read(output))
precondition(recovered.height == 715 && recovered.segments == 1 && recoveredPixels == flingReference)
print("PASS  同一快滑轨迹：旧节奏输出 397 行，新节奏补采中间帧后完整输出 715 行，逐像素一致")

// 保持同样的 273 行位移，固定栏较小时四帧本身就有可靠的正文重叠。
func slimBarPage(_ offset: Int, _ h: Int, _ seed: Int = 0) -> [UInt8] {
    (0..<h).flatMap { y in (0..<width).map { x in
        if y < 12 { return UInt8(26) }
        if y >= h - 14 { return UInt8(205) }
        return content(x, y - 12 + offset, seed)
    } }
}
let wideJump = flingOffsets.map { imageFile(slimBarPage($0, height), "wide-jump-\($0).png") }
let wideOutput = try Stitcher.render(frames: wideJump, to: output)
let wideExpected = try rgba(Stitcher.read(imageFile(slimBarPage(0, 715), "wide-reference.png", 715)))
let widePixels = try rgba(Stitcher.read(output))
precondition(wideOutput.height == 715 && wideOutput.segments == 1 && widePixels == wideExpected)
let unrelated = imageFile(slimBarPage(318, height, 6197), "unrelated.png")
do {
    _ = try Stitcher.render(frames: [wideJump[1], unrelated], to: output)
    fatalError("大位移兜底不应连接不相关的正文")
} catch CaptureError.noScroll {}
print("PASS  78% 大位移：有正文重叠时四帧原样拼全，固定栏各保留一次，无关页面拒绝连接")

// 第一帧含展开动画，后续同一页的紧凑岛、两侧状态栏及全部可见正文须逐像素保留。
func islandFrame(_ offset: Int, _ box: CGRect, _ name: String, _ h: Int = height) -> URL {
    var data = pixels(offset, h)
    for y in 0..<top {
        for x in 0..<width {
            let statusMark = (y == 13 || y == 14) && (x < 27 || x > width - 21)
            data[y * width + x] = box.contains(CGPoint(x: x, y: y)) || statusMark ? 0 : 238
        }
    }
    return imageFile(data, name, h)
}

let compact = CGRect(x: 46, y: 6, width: 100, height: 18)
let expanded = islandFrame(0, CGRect(x: 7, y: 6, width: 178, height: 41), "expanded.png")
let shrinking = islandFrame(0, CGRect(x: 25, y: 6, width: 142, height: 35), "shrinking.png")
let stable = [0, 37, 70].map { islandFrame($0, compact, "compact-\($0).png") }
// 录制入口刚收起时也可能先出现普通小黑岛，同一位置随后到达的清晰紧凑帧应优先。
let idleIsland = islandFrame(0, CGRect(x: 67, y: 6, width: 58, height: 18), "idle-island.png")
let stableResult = try Stitcher.render(frames: [expanded, shrinking, idleIsland] + stable + [expanded], to: output)
let stableReference = islandFrame(0, compact, "compact-reference.png", height + 70)
let stablePixels = try rgba(Stitcher.read(output))
let referencePixels = try rgba(Stitcher.read(stableReference))
precondition(stableResult.height == height + 70 && stablePixels == referencePixels)
print("PASS  跳过展开及缩回的灵动岛，紧凑状态栏及正文逐像素保留")

let disjoint = [0, 39, 82].enumerated().map { imageFile(pixels($0.element, height, seed: 9123), "other-\($0.offset).png") }
let partial = try Stitcher.render(frames: frames + disjoint, to: output)
precondition(partial.segments == 2 && partial.height == result.height)
print("PASS  页面切换：保留最长连续区间并标记分段")

// 同一批窄文字行全部落在旧的等距采样行之间时，仍应找到真实位移。
let thinHeight = 720
func thinRows(_ offset: Int) -> [UInt8] {
    (0..<thinHeight).flatMap { y -> [UInt8] in
        let row = y + offset
        return (0..<width).map { x in
            row % 36 < 2 ? content(x, row / 36 * 13, 71) : 245
        }
    }
}
let thinFiles = [0, 72, 144].map { imageFile(thinRows($0), "thin-\($0).png", thinHeight) }
let thinResult = try Stitcher.render(frames: thinFiles, to: output)
precondition(thinResult.height == thinHeight + 144)
let thinReference = (0..<(thinHeight + 144)).flatMap { y -> [UInt8] in
    (0..<width).map { x in y % 36 < 2 ? content(x, y / 36 * 13, 71) : 245 }
}
let thinExpected = try rgba(Stitcher.read(imageFile(thinReference, "thin-reference.png", thinHeight + 144)))
let thinActual = try rgba(Stitcher.read(output))
precondition(thinActual == thinExpected)
print("PASS  稀疏细文字列表：相邻取样间的文字行也能识别")

let pattern = imageFile((0..<height).flatMap { y in (0..<width).map { x in content(x, y % 24, 0) } }, "pattern.png")
let shifted = imageFile((0..<height).flatMap { y in (0..<width).map { x in content(x, (y + 11) % 24, 0) } }, "shifted.png")
for list in [[overlay, overlay], [frames[0], frames[0]], [pattern, shifted]] {
    do {
        _ = try Stitcher.render(frames: list, to: output)
        fatalError("静止或不可区分的周期画面不应生成长图")
    } catch CaptureError.noScroll {}
}
print("PASS  纯色、静止和重复行歧义：可解释地终止")

// 分开验证无帧、仅浮层、静止和重复纹理，诊断须能随会话 Codable 往返。
var emptyScan = Stitcher.Scan()
precondition(emptyScan.diagnostics.failureReason.contains("0帧"))
try emptyScan.append(expanded)
try emptyScan.append(shrinking)
precondition(emptyScan.diagnostics.frames == 2 && emptyScan.diagnostics.excluded == 2)
precondition(emptyScan.diagnostics.failureReason.contains("浮层"))
var stillScan = Stitcher.Scan()
try stillScan.append(frames[0])
try stillScan.append(frames[0])
precondition(stillScan.diagnostics.rejections["insufficientFeatures"] == 1)
var repeatScan = Stitcher.Scan()
try repeatScan.append(pattern)
try repeatScan.append(shifted)
precondition(repeatScan.diagnostics.rejections["ambiguous"] == 1)
let recorded = try JSONDecoder().decode(Stitcher.Diagnostics.self, from: JSONEncoder().encode(repeatScan.diagnostics))
precondition(recorded.failureReason == repeatScan.diagnostics.failureReason && recorded == repeatScan.diagnostics)
print("PASS  失败诊断区分无帧、浮层、静止与歧义，记录可序列化复原")

// 收放控制中心时，屏幕上方的一小组控件会移动，后面的页面始终静止。
let panelAnimation = [0, 8, 16].map { offset in
    let bytes: [UInt8] = (0..<height).flatMap { y in
        (0..<width).map { x in
            (60..<118).contains(y) ? content(x, y + offset, 0) : UInt8(100)
        }
    }
    return imageFile(bytes, "panel-\(offset).png")
}
do {
    _ = try Stitcher.render(frames: panelAnimation, to: output)
    fatalError("仅有系统控件动画时不应生成长图")
} catch CaptureError.noScroll {}
print("PASS  页面静止时，局部控件动画不生成长图")

// 使用正文排版与 JPEG 压缩覆盖视频取样的实际输入形式。

let phoneWidth = 750
let phoneHeight = 1500
let documentHeight = 4900
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
func bitmap(_ w: Int, _ h: Int) -> CGContext {
    CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
              space: rgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
}
let page = bitmap(phoneWidth, documentHeight)
page.setFillColor(CGColor(gray: 1, alpha: 1))
page.fill(CGRect(x: 0, y: 0, width: phoneWidth, height: documentHeight))
let font = CTFontCreateWithName("PingFangSC-Regular" as CFString, 27, nil)
let phrases = ["轻点上方的录制按钮", "沿着河岸继续向前走", "记录本周沿途的见闻", "午后的风穿过树梢", "在页面底部查看其他内容", "读到这里可以稍作停留", "下一站，继续出发"]
for n in 0..<98 {
    let line = String(n + 1) + "    " + phrases[(n * 11) % 7] + "，" + phrases[(n / 3) % 7]
    let text = NSAttributedString(string: line, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.12, alpha: 1)
    ])
    page.textPosition = CGPoint(x: 28 + n % 3 * 12, y: documentHeight - 45 - n * 49)
    CTLineDraw(CTLineCreateWithAttributedString(text), page)
}
let article = page.makeImage()!
let normalOffsets = [0, 5, 27, 94, 198, 319, 508, 570, 672, 701, 767, 803, 843, 850]
let encoded = normalOffsets.enumerated().map { index, offset in
    let ctx = bitmap(phoneWidth, phoneHeight)
    let crop = article.cropping(to: CGRect(x: 0, y: offset, width: phoneWidth, height: phoneHeight - 220))!
    ctx.draw(crop, in: CGRect(x: 0, y: 100, width: phoneWidth, height: phoneHeight - 220))
    ctx.setFillColor(CGColor(gray: 0.91, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: phoneWidth, height: 100))
    ctx.setFillColor(CGColor(gray: 0.82, alpha: 1))
    ctx.fill(CGRect(x: 0, y: phoneHeight - 120, width: phoneWidth, height: 120))
    let url = folder.appendingPathComponent("text-\(index).jpg")
    let sink = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(sink, ctx.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
    precondition(CGImageDestinationFinalize(sink))
    return url
}
let articleResult = try Stitcher.render(frames: encoded, to: output)
precondition(articleResult.height == phoneHeight + normalOffsets.last! && articleResult.segments == 1,
             "排版文本偏移错误：高度 \(articleResult.height)，区间 \(articleResult.segments)")
print("PASS  中文正文、固定栏与 JPEG 压缩：导出宽 750、高 2350 像素，连续区间完整")
