import AppKit
import DarkroomCore
import SwiftUI

/// Progress, mark buttons (P / X / U) and the filmstrip filter.
struct CullingHeader: View {
    @Environment(DarkroomViewModel.self) private var model
    var body: some View {
        // Narrow windows: wrap to two rows, then turn the filter into a menu. Nothing is clipped.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { browse; progress; Spacer(minLength: 8); marks; trash; filter(segmented: true) }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) { browse; progress; Spacer(minLength: 8); filter(segmented: true) }
                HStack(spacing: 12) { marks; trash; Spacer(minLength: 0) }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) { browse; progress; Spacer(minLength: 8); filter(segmented: false) }
                HStack(spacing: 12) { marks; trash; Spacer(minLength: 0) }
            }
        }
        .buttonStyle(.bordered)
        .disabled(model.selection == nil)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var browse: some View {
        Picker("", selection: Bindable(model).browseMode) {
            ForEach(DarkroomViewModel.BrowseMode.allCases, id: \.self) { mode in
                Text(model.strings.browseModeTitle(mode)).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(model.strings.headerProgressLine(stacks: model.stacks.isEmpty ? nil : model.stackProgress,
                                                  photos: model.cullProgress))
                .font(.callout.monospacedDigit())
            Text(model.strings.fourStateLine(model.cullProgress))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        .fixedSize()
    }

    private var marks: some View {
        HStack(spacing: 6) {
            ForEach(MarkButton.all, id: \.key) { button in
                Button { model.setMark(button.mark) } label: {
                    Label(model.strings.markTitle(button.mark) + " · " + button.key.uppercased(), systemImage: button.symbol)
                }
                .keyboardShortcut(KeyEquivalent(Character(button.key)), modifiers: [])
                .markButtonStyle(button.mark, current: model.selectedMark)
            }
        }
        .fixedSize()
    }

    private var trash: some View {
        Menu {
            Button(model.strings.text("Move Rejects to Trash…")) { model.requestTrashRejects(.selection) }
            Button(model.strings.text("Move All Rejects to Trash…")) { model.requestTrashRejects(.allRejected) }
            if model.lastTrash != nil {
                Divider()
                Button(model.strings.text("Restore from Trash")) { Task { await model.restoreLastTrash() } }
            }
        } label: {
            Label(model.strings.text("Move to Trash"), systemImage: "trash")
        }
        .fixedSize()
    }

    @ViewBuilder private func filter(segmented: Bool) -> some View {
        let picker = Picker("", selection: Bindable(model).filter) {
            ForEach(CullFilter.allCases, id: \.self) { filter in
                Text(model.strings.filterTitle(filter, count: model.cullProgress.count(for: filter))).tag(filter)
            }
        }
        .labelsHidden()
        if segmented { picker.pickerStyle(.segmented).fixedSize() } else { picker.pickerStyle(.menu).fixedSize() }
    }
}

/// The four marking buttons: P keep, A alternate, X reject, U undecided (clears the mark).
struct MarkButton {
    let key: String
    let mark: CullMark?
    let symbol: String
    let tint: Color?

    static let all = [
        MarkButton(key: "p", mark: .keep, symbol: CullMark.keep.symbolName, tint: .green),
        MarkButton(key: "a", mark: .alternate, symbol: CullMark.alternate.symbolName, tint: .orange),
        MarkButton(key: "x", mark: .reject, symbol: CullMark.reject.symbolName, tint: .red),
        MarkButton(key: "u", mark: nil, symbol: "circle", tint: nil)
    ]
}

extension MarkTone {
    var color: Color {
        switch self {
        case .keep: .green
        case .alternate: .orange
        case .reject: .red
        case .undecided: .gray
        }
    }
}

extension ContentCategory {
    var symbolName: String {
        switch self {
        case .all: "photo.on.rectangle"
        case .landscape: "mountain.2"
        case .people: "person.2"
        case .mixed: "person.crop.rectangle"
        case .undetermined: "questionmark.circle"
        }
    }
}

/// The selection area's common card: rounded, light background, a border in the state colour.
struct CardStyle: ViewModifier {
    let tint: Color?
    let highlighted: Bool
    var borderWidth: Double = 1.5
    func body(content: Content) -> some View {
        content
            .padding(6)
            .background((tint ?? Color.secondary).opacity(tint == nil ? 0.08 : 0.12), in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .stroke(highlighted ? Color.accentColor : (tint ?? .clear),
                            lineWidth: highlighted ? max(3, borderWidth) : borderWidth)
            }
    }
}

/// Step 33: the one thumbnail badge used by the filmstrip and the stack view. Solid circle
/// (≥ 16 pt) in the state colour with a white symbol; undecided photos get no badge.
struct MarkBadge: ViewModifier {
    let tone: MarkTone
    func body(content: Content) -> some View {
        content.overlay(alignment: .topTrailing) {
            if tone.showsThumbnailBadge, let glyph = tone.badgeGlyph {
                Image(systemName: glyph)
                    .font(.system(size: 10, weight: .heavy))
                    .foregroundStyle(.white)
                    .frame(width: MarkTone.thumbnailBadgeDiameter, height: MarkTone.thumbnailBadgeDiameter)
                    .background(tone.color, in: Circle())
                    .overlay(Circle().stroke(.white, lineWidth: 1.5))
                    .shadow(radius: 1)
                    .padding(4)
            }
        }
    }
}

/// Step 33: read-only state badge in the top-left corner of the large preview.
struct PreviewMarkBadge: View {
    @Environment(DarkroomViewModel.self) private var model
    let mark: CullMark?
    var body: some View {
        let tone = MarkTone(mark)
        Label(model.strings.previewBadgeTitle(tone), systemImage: tone == .undecided ? "circle" : (tone.badgeGlyph ?? "circle"))
            .font(.callout.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(tone.color, in: RoundedRectangle(cornerRadius: 8))
            .shadow(radius: 2)
            .padding(14)
    }
}

/// Step 33: a mark button filled with its state colour when it is the photo's state, else secondary.
struct MarkStateButtonStyle: ViewModifier {
    let mark: CullMark?
    let current: CullMark?
    func body(content: Content) -> some View {
        if MarkTone.isHighlighted(button: mark, current: current) {
            content.buttonStyle(.borderedProminent).tint(MarkTone(mark).color)
        } else {
            content.buttonStyle(.bordered).tint(nil)
        }
    }
}

extension View {
    func cardStyle(tint: Color?, highlighted: Bool, borderWidth: Double = 1.5) -> some View {
        modifier(CardStyle(tint: tint, highlighted: highlighted, borderWidth: borderWidth))
    }

    func markBadge(_ mark: CullMark?) -> some View { modifier(MarkBadge(tone: MarkTone(mark))) }

    func markButtonStyle(_ mark: CullMark?, current: CullMark?) -> some View {
        modifier(MarkStateButtonStyle(mark: mark, current: current))
    }
}

/// A clickable row of the left column with a count.
struct SidebarRow: View {
    let title: String
    let symbol: String
    let count: Int
    let tint: Color?
    let isCurrent: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack {
                Label {
                    Text(title)
                } icon: {
                    Image(systemName: symbol).foregroundStyle(tint ?? .secondary)
                }
                Spacer(minLength: 6)
                Text("\(count)").monospacedDigit().foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(isCurrent ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

extension CullMark {
    var symbolName: String {
        switch self {
        case .keep: "checkmark.circle.fill"
        case .alternate: "star.circle.fill"
        case .reject: "xmark.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .keep: .green
        case .alternate: .orange
        case .reject: .red
        }
    }
}

/// Horizontal strip of the folder's photos that pass the filter.
struct Filmstrip: View {
    @Environment(DarkroomViewModel.self) private var model

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(model.visibleImages, id: \.self) { url in
                        FilmstripItem(url: url, mark: model.mark(of: url),
                                      revision: model.sessions[url]?.revision ?? 0,
                                      isSelected: model.selection == url,
                                      isInSelection: model.selectionSet.contains(url))
                            .id(url)
                            .onTapGesture { model.click(url, modifier: .current) }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .frame(height: 112)
            .onChange(of: model.selection) { _, selection in
                if let selection { withAnimation { proxy.scrollTo(selection, anchor: .center) } }
            }
        }
    }
}

/// First screen after import: one card per stack (cover = sharpest photo, photo count).
/// Day and scene are filters. Click opens a stack; ⌘-click selects stacks for merging.
struct StacksBrowser: View {
    @Environment(DarkroomViewModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                if let open = model.openStack {
                    Button(model.strings.text("Back to stacks")) { model.closeStack() }
                    Text("\(open.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer()
                    Button(model.strings.text("Split out")) { model.splitSelectedOut() }
                        .disabled(open.count < 2 || model.selection.map { !open.photos.contains($0) } ?? true)
                    Button(model.strings.text("Split all")) { model.splitOpenStack() }
                        .disabled(open.count < 2)
                    Button(model.strings.text("Finish stack, next")) { model.finishStackAndAdvance() }
                        .buttonStyle(.borderedProminent)
                } else {
                    Picker("", selection: Bindable(model).dayFilter) {
                        Text(model.strings.dayFilterTitle(nil)).tag(String?.none)
                        ForEach(model.availableDays, id: \.self) { Text($0).tag(String?.some($0)) }
                    }
                    .labelsHidden().frame(width: 150)
                    Spacer()
                    if model.selectedStackIDs.count >= 2 {
                        Button(model.strings.mergeTitle(count: model.selectedStackIDs.count)) { model.mergeSelectedStacks() }
                    }
                }
            }
            .buttonStyle(.bordered)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 10) {
                    if let open = model.openStack {
                        ForEach(open.photos, id: \.self) { url in
                            VStack(spacing: 3) {
                                FilmstripItem(url: url, mark: model.mark(of: url),
                                              revision: model.sessions[url]?.revision ?? 0,
                                              isSelected: model.selection == url)
                                    .onTapGesture { model.selection = url }
                                if let sharpness = model.metrics(of: url)?.sharpness {
                                    Text(model.strings.sharpnessPercent(sharpness)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                                }
                                HStack(spacing: 3) {
                                    let current = model.mark(of: url)
                                    Button(model.strings.text("Pick")) { model.pick(url) }
                                        .markButtonStyle(.keep, current: current)
                                    Button(model.strings.markTitle(.alternate)) { model.markInStack(url, .alternate) }
                                        .markButtonStyle(.alternate, current: current)
                                    Button(model.strings.markTitle(nil)) { model.markInStack(url, nil) }
                                        .markButtonStyle(nil, current: current)
                                }
                                .controlSize(.small)
                            }
                        }
                    } else {
                        ForEach(model.visibleStacks) { stack in
                            StackCard(stack: stack, decided: model.isDecided(stack),
                                      isMergeSelected: model.selectedStackIDs.contains(stack.id))
                                .onTapGesture {
                                    if NSEvent.modifierFlags.contains(.command) { model.toggleStackSelection(stack.id) }
                                    else { model.openStack(stack.id) }
                                }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .padding(12)
        .frame(height: 220)
    }
}

struct StackCard: View {
    @Environment(DarkroomViewModel.self) private var model
    let stack: PhotoStack
    let decided: Bool
    let isMergeSelected: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            AsyncImageView(url: stack.cover, maxPixelSize: 320)
                .frame(width: 132, height: 92)
                .clipShape(RoundedRectangle(cornerRadius: 7))
            Text(model.strings.stackCardTitle(stack)).font(.caption.weight(.semibold)).lineLimit(1)
            HStack(spacing: 6) {
                Text(model.strings.stackCardTime(stack)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Label(model.strings.stackCardStatus(stack, marks: model.marks, unreviewed: model.unreviewedAlternates),
                      systemImage: decided ? "checkmark.circle.fill" : "circle.dashed")
                    .font(.caption2.weight(decided ? .semibold : .regular))
                    .foregroundStyle(decided ? Color.green : Color.secondary)
                    .lineLimit(1)
            }
        }
        .frame(width: 132)
        .cardStyle(tint: decided ? .green : nil, highlighted: isMergeSelected)
    }
}

struct SceneChip: View {
    @Environment(DarkroomViewModel.self) private var model
    let label: SceneLabel?

    var body: some View {
        if let label {
            Label(model.strings.sceneTitle(label), systemImage: symbol(label))
                .font(.caption.weight(.medium))
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(.quaternary, in: Capsule())
        }
    }

    private func symbol(_ label: SceneLabel) -> String {
        switch label {
        case .people: "person.2"
        case .landscape: "mountain.2"
        case .mixed: "person.crop.rectangle"
        }
    }
}

struct FilmstripItem: View {
    let url: URL
    let mark: CullMark?
    let revision: Int
    let isSelected: Bool
    var isInSelection = false

    var body: some View {
        VStack(spacing: 3) {
            AsyncImageView(url: url, maxPixelSize: 240)
                .frame(width: 96, height: 68)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .markBadge(mark)
                .overlay(alignment: .bottomLeading) {
                    if revision > 0 {
                        Text("#\(revision)").font(.caption2.bold()).padding(3).foregroundStyle(.white)
                    }
                }
            Text(url.lastPathComponent)
                .font(.caption2)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 96)
        }
        .cardStyle(tint: mark.map { MarkTone($0).color }, highlighted: isSelected || isInSelection,
                   borderWidth: MarkTone(mark).thumbnailBorderWidth)
    }
}

struct PhotoRow: View {
    let url: URL
    let badge: String?
    let isWarning: Bool

    var body: some View {
        HStack(spacing: 10) {
            AsyncImageView(url: url, maxPixelSize: 160)
                .frame(width: 56, height: 42)
                .clipShape(RoundedRectangle(cornerRadius: 5))
            Text(url.lastPathComponent)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            if let badge {
                Text(badge)
                    .font(.caption)
                    .foregroundStyle(isWarning ? Color.orange : Color.secondary)
            }
        }
    }
}

extension PhotoSelectionSet.Modifier {
    /// The modifier held during the current click (⌘ wins over ⇧).
    static var current: PhotoSelectionSet.Modifier {
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) { return .command }
        if flags.contains(.shift) { return .shift }
        return .none
    }
}
