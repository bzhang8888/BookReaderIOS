import SwiftUI
import UIKit

/// 选择文字: the chapter in a native, selectable (read-only) text view, so any part of it -- not just
/// a whole paragraph -- can be selected with the system drag handles. The selection's edit menu
/// carries the reference reader's own actions (净化 / 全文搜索 / 百科 / 网络搜索 / 朗读) ahead of the
/// system ones (拷贝, 查询, 共享 ...). Opened from a paragraph's long-press menu with that paragraph
/// already selected; selecting in place on the reading page itself would compete with the page's
/// own scroll/tap gestures.
struct SelectableTextSheet: View {
    enum Action {
        case purify, search, dictionary, webSearch, readAloud
    }

    let title: String
    let text: String
    /// Initially selected range (UTF-16 offsets into `text`).
    let initialSelection: NSRange
    var fontSize: CGFloat = 18
    let onAction: (Action, String) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SelectableTextView(
                text: text, initialSelection: initialSelection, fontSize: fontSize
            ) { action, selected in
                onAction(action, selected)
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
    let onAction: (SelectableTextSheet.Action, String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onAction: onAction) }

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
        let onAction: (SelectableTextSheet.Action, String) -> Void

        init(onAction: @escaping (SelectableTextSheet.Action, String) -> Void) {
            self.onAction = onAction
        }

        func textView(
            _ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            let selected = (textView.text as NSString).substring(with: range)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !selected.isEmpty else { return UIMenu(children: suggestedActions) }
            let make: (String, String, SelectableTextSheet.Action) -> UIAction = { [weak self] title, image, action in
                UIAction(title: title, image: UIImage(systemName: image)) { _ in
                    self?.onAction(action, selected)
                }
            }
            let custom = UIMenu(options: .displayInline, children: [
                make("净化", "wand.and.stars", .purify),
                make("全文搜索", "magnifyingglass", .search),
                make("百科", "character.book.closed", .dictionary),
                make("网络搜索", "globe", .webSearch),
                make("朗读", "waveform", .readAloud),
            ])
            return UIMenu(children: [custom] + suggestedActions)
        }
    }
}
