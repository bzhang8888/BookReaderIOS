import SwiftUI
import UIKit
import BookSourceModel
import WebBookOrchestrator
import Persistence

/// One paragraph of 正文, with highlight-rule colouring, 字距 and line spacing. SwiftUI `Text`
/// can't justify, so with 两端对齐 on the paragraph is drawn by a UILabel (TextKit, the same engine
/// the paginator measures with); otherwise it stays a plain `Text`.
struct ReaderParagraphText: View {
    /// Leading full-width spaces (首行缩进), already decided by the caller.
    let prefix: String
    let segments: [HighlightRuleApplier.Segment]
    let font: UIFont
    let color: Color
    let lineSpacing: CGFloat
    let kerning: CGFloat
    let justified: Bool
    /// 划线 runs (ranges relative to the text after `prefix`). Drawn by the UILabel path, which
    /// can paint a background behind part of a line; it follows `justified` for alignment.
    var marks: [AnnotationMark] = []

    var body: some View {
        if justified || !marks.isEmpty {
            JustifiedLabel(text: attributedText)
        } else {
            styledText
                .font(Font(font as CTFont))
                .lineSpacing(lineSpacing)
        }
    }

    private var styledText: Text {
        segments.reduce(Text(prefix).kerning(kerning)) { partial, segment in
            if let rule = segment.rule {
                return partial + Text.highlighted(segment.text, rule: rule).kerning(kerning)
            }
            return partial + Text(segment.text).foregroundStyle(color).kerning(kerning)
        }
    }

    private var attributedText: NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.alignment = justified ? .justified : .natural
        let base: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: UIColor(color), .kern: kerning, .paragraphStyle: style,
        ]
        let result = NSMutableAttributedString(string: prefix, attributes: base)
        for segment in segments {
            var attributes = base
            if let rule = segment.rule {
                attributes[.foregroundColor] = UIColor(Color(hex: rule.colorHex ?? "") ?? .orange)
                if rule.resolvedIsBold,
                   let bold = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.traitBold)) {
                    attributes[.font] = UIFont(descriptor: bold, size: font.pointSize)
                }
                if rule.resolvedIsUnderlined {
                    attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                }
            }
            result.append(NSAttributedString(string: segment.text, attributes: attributes))
        }
        let prefixLength = (prefix as NSString).length
        for mark in marks {
            let location = prefixLength + mark.range.location
            guard location < result.length else { continue }
            let range = NSRange(location: location, length: min(mark.range.length, result.length - location))
            switch mark.style {
            case .highlight:
                result.addAttribute(.backgroundColor, value: mark.color.uiColor.withAlphaComponent(0.32), range: range)
            case .underline:
                result.addAttribute(.underlineStyle, value: NSUnderlineStyle.thick.rawValue, range: range)
                result.addAttribute(.underlineColor, value: mark.color.uiColor, range: range)
            }
        }
        return result
    }
}

/// A multi-line UILabel sized to the width SwiftUI offers (justified text).
struct JustifiedLabel: UIViewRepresentable {
    let text: NSAttributedString

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 0
        label.backgroundColor = .clear
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
        if label.attributedText != text { label.attributedText = text }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView label: UILabel, context: Context) -> CGSize? {
        if label.attributedText != text { label.attributedText = text }
        let width = proposal.width ?? UIScreen.main.bounds.width
        guard width > 0, width.isFinite else { return nil }
        let fitted = label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(fitted.height))
    }
}
