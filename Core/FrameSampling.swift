/**
 按视频呈现时间为录屏帧限速；重新开始录制或时间轴回退时从当前帧重新计时。
 */
struct FrameSampling {
    // 上次允许编码的时间（秒），静态重复帧也占用一次编码机会。
    private var previous: Double?

    mutating func accept(_ time: Double) -> Bool {
        guard time.isFinite else { return false }
        // 目标为每秒 20 帧，微秒容差避免 60 Hz 时间轴的浮点舍入跳过整帧。
        if let previous, time >= previous, time - previous < 0.05 - 0.000001 { return false }
        previous = time
        return true
    }
}
