import SwiftUI
import UIKit
import Persistence

extension AnnotationColor {
    var uiColor: UIColor {
        let value = UInt32(hex, radix: 16) ?? 0xF2A600
        return UIColor(
            red: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255, alpha: 1
        )
    }

    var color: Color { Color(uiColor) }
}

/// What the 目录 drawer's 标注 tab works on.
struct AnnotationTabSource {
    let store: TextAnnotationStore
    let bookKey: String
    let bookTitle: String
    let bookAuthor: String
    /// Called after the tab edits or deletes one, so the page redraws its 划线.
    let onChange: () -> Void
}

/// 划线 / 笔记 editor: the passage, its style and colour, the note, delete.
struct AnnotationEditView: View {
    let onSave: (TextAnnotation) -> Void
    let onDelete: (TextAnnotation) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft: TextAnnotation
    @State private var isConfirmingDelete = false

    init(annotation: TextAnnotation, onSave: @escaping (TextAnnotation) -> Void, onDelete: @escaping (TextAnnotation) -> Void) {
        self.onSave = onSave
        self.onDelete = onDelete
        _draft = State(initialValue: annotation)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(draft.text)
                        .textSelection(.enabled)
                } header: {
                    Text(draft.chapterTitle)
                }

                Section("样式") {
                    Picker("样式", selection: $draft.style) {
                        ForEach(TextAnnotation.Style.allCases) { style in
                            Text(style.displayName).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)
                    HStack(spacing: 18) {
                        ForEach(AnnotationColor.allCases) { color in
                            Button {
                                draft.color = color
                            } label: {
                                Circle()
                                    .fill(color.color)
                                    .frame(width: 28, height: 28)
                                    .overlay {
                                        if draft.color == color {
                                            Circle()
                                                .stroke(Color.primary, lineWidth: 2)
                                                .padding(-4)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(color.displayName + "色")
                            .accessibilityAddTraits(draft.color == color ? [.isButton, .isSelected] : [.isButton])
                        }
                    }
                    .padding(.vertical, 6)
                }

                Section("笔记") {
                    TextEditor(text: Binding(get: { draft.note ?? "" }, set: { draft.note = $0 }))
                        .frame(minHeight: 140)
                }

                Section {
                    Button("删除划线", role: .destructive) { isConfirmingDelete = true }
                }
            }
            .navigationTitle("划线")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        var saved = draft
                        let note = (saved.note ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        saved.note = note.isEmpty ? nil : note
                        saved.updatedAt = Date()
                        onSave(saved)
                        dismiss()
                    }
                }
            }
            .confirmationDialog("删除这条划线和它的笔记？", isPresented: $isConfirmingDelete, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    onDelete(draft)
                    dismiss()
                }
            }
        }
    }
}

/// One 划线 in a list: a bar in its colour, the passage, the note, the chapter.
struct AnnotationRow: View {
    let annotation: TextAnnotation

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Capsule()
                .fill(annotation.color.color)
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 3) {
                Text(annotation.text)
                    .font(.subheadline)
                    .lineLimit(3)
                if annotation.hasNote, let note = annotation.note {
                    Label(note, systemImage: "square.and.pencil")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Text(annotation.chapterTitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}
