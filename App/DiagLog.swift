import Foundation
import Combine

/// سجل تشخيصي بسيط يُعرض في الواجهة أثناء تسجيل الدخول والتنزيل والرفع.
///
/// قاعدة صارمة: لا تُمرَّر لهذا السجل أي توكنات أو أسرار أو توقيعات أو روابط
/// موقعة (SAS). المتصلون مسؤولون عن تسجيل المرحلة والحالة والمدة فقط،
/// وهنا نقصّ طول السطر دفاعياً حتى لا يتسرب جسم رد طويل بالخطأ.
@MainActor
final class DiagLog: ObservableObject {
    static let shared = DiagLog()

    @Published private(set) var lines: [String] = []

    /// حد أعلى لعدد الأسطر المحفوظة حتى لا ينمو السجل بلا نهاية
    /// أثناء رفع ملفات كبيرة على كتل كثيرة.
    private let maxLines = 2000
    private let maxLineLength = 500

    private init() {}

    /// يضيف سطراً بصيغة "[HH:mm:ss] stage → msg".
    func log(_ stage: String, _ msg: String) {
        let components = Calendar.current.dateComponents([.hour, .minute, .second], from: Date())
        let stamp = String(
            format: "[%02d:%02d:%02d]",
            components.hour ?? 0,
            components.minute ?? 0,
            components.second ?? 0
        )
        var line = "\(stamp) \(stage) → \(msg)"
        if line.count > maxLineLength {
            line = String(line.prefix(maxLineLength)) + "…"
        }
        lines.append(line)
        if lines.count > maxLines {
            lines.removeFirst(lines.count - maxLines)
        }
    }

    func clear() {
        lines.removeAll()
    }

    /// السجل كاملاً كنص واحد، جاهز للنسخ أو المشاركة.
    var text: String {
        lines.joined(separator: "\n")
    }
}
