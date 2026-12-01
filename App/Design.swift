import SwiftUI

/**
 Unroll 的纸张、墨色及录屏强调色。
 */
enum Ink {
    static let paper = Color(red: 0.976, green: 0.970, blue: 0.946)
    static let green = Color(red: 0.087, green: 0.188, blue: 0.162)
    static let quiet = Color(red: 0.320, green: 0.379, blue: 0.338)
    static let line = Color(red: 0.82, green: 0.84, blue: 0.79)
}

/**
 主要操作使用统一的墨绿色按钮。
 */
struct ActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).frame(maxWidth: .infinity).padding(.vertical, 16)
            .foregroundStyle(.white).background(Ink.green, in: RoundedRectangle(cornerRadius: 15))
            .opacity(configuration.isPressed ? 0.78 : 1)
    }
}
