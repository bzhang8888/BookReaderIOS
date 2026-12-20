import SwiftUI
import UIKit
import Persistence

/// 选择文字: the chapter in a native, selectable (read-only) text view, so any part of it -- not just
/// a whole paragraph -- can be selected with the system drag handles. The selection's edit menu
/// carries the reference reader's own actions (划线 / 写笔记 / 净化 / 全文搜索 / 百科 / 网络搜索 / 朗读)
/// ahead of the system ones (拷贝, 查询, 共享 ...). Opened from a paragraph's long-press menu with that
/// paragraph already selected; selecting in place on the reading page itself would compete with the
/// page's own scroll/tap gestures.
struct SelectableTextSheet: View {
    enum Action: Equatable {
        case purify, search, dictionary, webSearch, readAloud
        /// 划线 in a style and colour, saved as an annotation on the selected passage.
        case annotate(TextAnnotation.Style, AnnotationColor)
        /// 写笔记: a highlight on the passage, then its note editor.
        case note
    }

    let title: String
    let text: String
    /// Initially selected range (UTF-16 offsets into `text`).
    let initialSelection: NSRange
    var fontSize: CGFloat = 18
    /// 划线 / 写笔记 only make sense when `text` is the chapter the annotation is saved against.
    var allowsAnnotations = false
    /// The action, the selected text (blank ends trimmed) and its range in `text`.
    let onAction: (Action, String, NSRange) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SelectableTextView(
                text: text, initialSelection: initialSelection, fontSize: fontSize, allowsAnnotations: allowsAnnotations
            ) { action, selected, range in
                onAction(action, selected, range)
                dismiss()
            }
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .safeAreaInset(edge: .top) {
                Text("拖动两端的圆点调整选中的文字，再从弹出的菜单里选择操作")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(.bar)
            }
        }
    }
}

private struct SelectableTextView: UIViewRepresentable {
    let text: String
    let initialSelection: NSRange
    let fontSize: CGFloat
    let allowsAnnotations: Bool
    let onAction: (SelectableTextSheet.Action, String, NSRange) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(allowsAnnotations: allowsAnnotations, onAction: onAction) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.font = .systemFont(ofSize: fontSize)
        view.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 32, right: 16)
        view.alwaysBounceVertical = true
        view.text = text
        view.delegate = context.coordinator
        let length = (text as NSString).length
        let range = NSRange(
            location: min(max(initialSelection.location, 0), length),
            length: min(max(initialSelection.length, 0), max(length - initialSelection.location, 0))
        )
        DispatchQueue.main.async {
            view.becomeFirstResponder()
            view.selectedRange = range
            view.scrollRangeToVisible(range)
        }
        return view
    }

    func updateUIView(_ uiView: UITextView, context: Context) {}

    final class Coordinator: NSObject, UITextViewDelegate {
        let allowsAnnotations: Bool
        let onAction: (SelectableTextSheet.Action, String, NSRange) -> Void

        init(allowsAnnotations: Bool, onAction: @escaping (SelectableTextSheet.Action, String, NSRange) -> Void) {
            self.allowsAnnotations = allowsAnnotations
            self.onAction = onAction
        }

        func textView(
            _ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            guard let selection = AnnotationAnchor.trimmedSelection(range, in: textView.text ?? "") else {
                return UIMenu(children: suggestedActions)
            }
            let make: (String, String, SelectableTextSheet.Action) -> UIAction = { [weak self] title, image, action in
                UIAction(title: title, image: UIImage(systemName: image)) { _ in
                    self?.onAction(action, selection.text, selection.range)
                }
            }
            var custom: [UIMenuElement] = []
            if allowsAnnotations {
                let colours: [UIMenuElement] = AnnotationColor.allCases.map { colour in
                    UIAction(
                        title: colour.displayName + "色高亮",
                        image: UIImage(systemName: "circle.fill")?.withTintColor(colour.uiColor, renderingMode: .alwaysOriginal)
                    ) { [weak self] _ in
                        self?.onAction(.annotate(.highlight, colour), selection.text, selection.range)
                    }
                }
                let underline = make("下划线", "underline", .annotate(.underline, .blue))
                custom.append(UIMenu(title: "划线", image: UIImage(systemName: "highlighter"), children: colours + [underline]))
                custom.append(make("写笔记", "square.and.pencil", .note))
            }
            custom += [
                make("净化", "wand.and.stars", .purify),
                make("全文搜索", "magnifyingglass", .search),
                make("百科", "character.book.closed", .dictionary),
                make("网络搜索", "globe", .webSearch),
                make("朗读", "waveform", .readAloud),
            ]
            return UIMenu(children: [UIMenu(options: .displayInline, children: custom)] + suggestedActions)
        }
    }
}
