import AppKit
import DarkroomCore
import SwiftUI

/// Right-hand inspector, in the order of the original app: file and date → screening →
/// look → suggestions → my notes → final requirement. Always visible while photos are open;
/// keeps its width when the window narrows (the photo shrinks instead).
struct InspectorPanel: View {
    static let width: CGFloat = 320
    @Environment(DarkroomViewModel.self) private var model

    var body: some View {
        ScrollView(.vertical) {
            if let url = model.selection {
                InspectorContent(url: url).id(url)
            } else {
                Text(model.strings.text("Select a photo to see its details."))
                    .font(.callout).foregroundStyle(.secondary).padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct InspectorContent: View {
    @Environment(DarkroomViewModel.self) private var model
    let url: URL
    @State private var shape: PhotoShape?

    var body: some View {
        let analysis = model.analysis(of: url)
        let final = model.finalRequirement(of: url)
        VStack(alignment: .leading, spacing: 18) {
            // File name and date
            VStack(alignment: .leading, spacing: 4) {
                Text(url.lastPathComponent).font(.headline).lineLimit(2).textSelection(.enabled)
                if let date = model.strings.inspectorDateLine(analysis) {
                    Text(date).font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    if let shape { Chip(text: model.strings.shapeTitle(shape), symbol: shape == .portrait ? "rectangle.portrait" : "rectangle") }
                    if let label = analysis?.label { Chip(text: model.strings.sceneTitle(label), symbol: "person.2") }
                    Chip(text: model.strings.markTitle(model.mark(of: url)), symbol: "circle.dashed")
                }
                .padding(.top, 4)
            }

            // Screening
            InspectorSection(title: model.strings.text("Screening")) {
                let rows = model.strings.screeningRows(analysis)
                if rows.isEmpty {
                    Text("—").font(.callout).foregroundStyle(.tertiary)
                }
                ForEach(rows) { row in
                    HStack(alignment: .firstTextBaseline) {
                        Text(row.label).foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Text(row.value).fontWeight(.semibold).monospacedDigit()
                    }
                    .font(.callout)
                }
            }

            // Look
            InspectorSection(title: model.strings.text("Look for both apps"), caption: model.strings.text("Shared by both apps")) {
                HStack(spacing: 0) {
                    ForEach(LookStyle.allCases, id: \.self) { style in
                        let on = final.style == style
                        Button { model.chooseStyle(style) } label: {
                            Text(model.strings.lookTitle(style)).frame(maxWidth: .infinity).padding(.vertical, 5)
                        }
                        .buttonStyle(.plain)
                        .background(on ? Color.accentColor : Color.secondary.opacity(0.12))
                        .foregroundStyle(on ? Color.white : Color.primary)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 6))
                Text(model.strings.styleDescription(final.style)
                     + (final.styleIsDefault ? " " + model.strings.styleChoiceTitle(nil, defaultStyle: final.style) : ""))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Suggestions
            let suggestions = model.requirementSuggestions(of: url)
            InspectorSection(title: model.strings.text("Post-processing suggestions"), caption: model.strings.text("Ticked ones are merged")) {
                if suggestions.isEmpty {
                    Text(model.strings.text("No suggestions")).font(.callout).foregroundStyle(.secondary)
                }
                ForEach(suggestions) { suggestion in
                    SuggestionCard(suggestion: suggestion, isOn: model.isChecked(suggestion, of: url)) {
                        model.toggleSuggestion(suggestion)
                    }
                }
            }

            // My notes
            InspectorSection(title: model.strings.text("My notes for the developer"), caption: model.strings.text("Saved automatically")) {
                NoteEditor(text: Binding(get: { model.requirement(of: url).note ?? "" }, set: { model.setNote($0) }),
                           placeholder: model.strings.text("e.g. Warm the people a little, keep more of the surroundings, don't press the sky too dark…"))
            }

            // Final requirement
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(model.strings.text("Final processing requirement")).font(.subheadline.weight(.semibold))
                    Spacer()
                    Button { model.copyFinalRequirement() } label: {
                        Label(model.strings.text("Copy"), systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.borderless).controlSize(.small)
                }
                Text(final.text).font(.callout).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))

            // 9. Marking: same action as the header buttons and the P / A / X keys.
            VStack(spacing: 8) {
                Button { model.setMark(.keep) } label: {
                    Label(model.strings.text("Keep · P"), systemImage: "checkmark.circle.fill")
                        .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent).tint(.green)
                HStack(spacing: 8) {
                    Button { model.setMark(.alternate) } label: {
                        Label(model.strings.text("Alternate · A"), systemImage: "star.circle.fill").frame(maxWidth: .infinity)
                    }
                    .tint(.orange)
                    Button { model.setMark(.reject) } label: {
                        Label(model.strings.text("Reject · X"), systemImage: "xmark.circle.fill").frame(maxWidth: .infinity)
                    }
                    .tint(.red)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(16)
        .task(id: url) {
            let target = url
            shape = await Task.detached { PhotoShape.of(target) }.value
        }
    }
}

struct InspectorSection<Content: View>: View {
    let title: String
    var caption: String? = nil
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
                if let caption { Text(caption).font(.caption).foregroundStyle(.secondary) }
            }
            content
        }
    }
}

struct Chip: View {
    let text: String
    let symbol: String

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.caption)
            .lineLimit(1)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Color.secondary.opacity(0.12), in: Capsule())
    }
}

/// One suggestion as a full-width card: big checkbox, icon, tinted by tone, the whole sentence.
struct SuggestionCard: View {
    let suggestion: RequirementSuggestion
    let isOn: Bool
    let toggle: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button(action: toggle) {
                Image(systemName: isOn ? "checkmark.square.fill" : "square")
                    .font(.title2)
                    .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: suggestion.kind.symbolName).foregroundStyle(tint).frame(width: 18)
                Text(suggestion.text).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .onTapGesture(perform: toggle)
        }
    }

    private var tint: Color {
        switch suggestion.kind.tone {
        case .action: .blue
        case .fine: .green
        case .attention: .orange
        }
    }
}

/// Multi-line notes with a placeholder; every change is saved by the view model.
struct NoteEditor: View {
    @Binding var text: String
    let placeholder: String

    var body: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $text)
                .font(.callout)
                .scrollContentBackground(.hidden)
                .padding(6)
            if text.isEmpty {
                Text(placeholder).font(.callout).foregroundStyle(.tertiary)
                    .padding(.horizontal, 11).padding(.vertical, 6)
                    .allowsHitTesting(false)
            }
        }
        .frame(minHeight: 96)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}
