import SwiftUI

/// 2.0 は "2x"、2.5 は "2.5x" のように余分な小数を出さない。
enum SpeedFormatter {
    static func label(for speed: Double) -> String {
        let rounded = (speed * 100).rounded() / 100
        if abs(rounded - rounded.rounded()) < 0.001 {
            return "\(Int(rounded.rounded()))x"
        }
        // 有効数字で丸めると 1.25 が "1.2x"、1.75 が "1.8x" になり、
        // 実際に鳴っている速さと表示が食い違う。小数第 2 位まで出して末尾の 0 を落とす。
        var text = String(format: "%.2f", rounded)
        while text.hasSuffix("0") { text.removeLast() }
        return text + "x"
    }
}
