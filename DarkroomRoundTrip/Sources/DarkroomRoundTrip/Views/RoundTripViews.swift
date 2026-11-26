import AppKit
import DarkroomCore
import SwiftUI

/// Slider + hold-Space comparison. Both images are drawn into the same rectangle,
/// so they are aligned at the same size and scale. All state lives in the view model.
struct ComparisonCanvas: View {
    @Environment(DarkroomViewModel.self) private var model
    let original: URL
    let edited: URL
    let revision: Int
    @State private var originalImage: NSImage?
    @State private var editedImage: NSImage?
    @FocusState private var focused: Bool

    var body: some View {
        GeometryReader { geometry in
            let imageSize = editedImage?.size ?? originalImage?.size ?? .zero
            let rect = ComparisonGeometry.fittedRect(imageSize: imageSize, in: geometry.size)
            let fraction: Double = {
                switch model.comparison.display {
                case let .slider(value): return value
                case .originalOnly: return 1
                case .preview: return 0
                }
            }()
            ZStack(alignment: .topLeading) {
                if let editedImage {
                    Image(nsImage: editedImage).resizable().scaledToFit()
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                }
                if let originalImage {
                    Image(nsImage: originalImage).resizable().scaledToFit()
                        .frame(width: rect.width, height: rect.height)
                        .mask(alignment: .leading) {
                            Rectangle().frame(width: rect.width * fraction)
                        }
                        .position(x: rect.midX, y: rect.midY)
                }
                if case .slider = model.comparison.display {
                    Rectangle().fill(.white).frame(width: 2, height: rect.height)
                        .position(x: rect.minX + rect.width * fraction, y: rect.midY)
                    label(model.strings.text("Original")).position(x: rect.minX + 44, y: rect.minY + 18)
                    label(model.strings.text("Edited")).position(x: rect.maxX - 44, y: rect.minY + 18)
                }
                label(model.strings.text("Hold Space to see the original"))
                    .position(x: geometry.size.width / 2, y: geometry.size.height - 18)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                model.setSliderFraction(ComparisonGeometry.fraction(atX: value.location.x, in: rect))
            })
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onAppear { focused = true }
        .onKeyPress(.space, phases: [.down, .up]) { press in
            if press.phase == .down { model.spaceDown() } else { model.spaceUp() }
            return .handled
        }
        .task(id: "\(original.path)|\(edited.path)|\(revision)") {
            let originalURL = original, editedURL = edited
            async let first = Task.detached { ImageThumbnailer.image(at: originalURL, maxPixelSize: 2560) }.value
            async let second = Task.detached { ImageThumbnailer.image(at: editedURL, maxPixelSize: 2560) }.value
            let (decodedOriginal, decodedEdited) = await (first, second)
            originalImage = decodedOriginal.map { NSImage(cgImage: $0, size: CGSize(width: $0.width, height: $0.height)) }
            editedImage = decodedEdited.map { NSImage(cgImage: $0, size: CGSize(width: $0.width, height: $0.height)) }
        }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(.black.opacity(0.55), in: Capsule())
            .foregroundStyle(.white)
    }
}

/// Result of "Export by Date": one line per kept photo, failures with their reason.
struct ShareResultPanel: View {
    @Environment(DarkroomViewModel.self) private var model
    let result: ShareResult

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label(model.strings.text("Share package"), systemImage: "calendar.badge.plus")
                    .font(.callout.weight(.semibold))
                Text(model.strings.shareSummary(result)).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(model.strings.text("Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([result.archive, result.folder]) }
                    .buttonStyle(.borderless)
                Button(model.strings.text("Dismiss")) { model.dismissShareResult() }
                    .buttonStyle(.borderless)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(result.manifest.results.enumerated()), id: \.offset) { _, entry in
                        Label(model.strings.shareResultLine(entry),
                              systemImage: entry.status == .exported ? "checkmark.circle" : "xmark.octagon")
                            .font(.caption)
                            .foregroundStyle(entry.status == .exported ? Color.secondary : Color.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxHeight: 110)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

/// Result of a batch check-out: one line per photo, failures with their reason.
struct BatchReportPanel: View {
    @Environment(DarkroomViewModel.self) private var model
    let report: BatchReport

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label(model.strings.text("Batch check-out"), systemImage: "square.stack.3d.down.right")
                    .font(.callout.weight(.semibold))
                Text(model.strings.batchSummary(report)).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(model.strings.text("Dismiss")) { model.dismissBatchReport() }
                    .buttonStyle(.borderless)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(report.entries.enumerated()), id: \.offset) { _, entry in
                        Label(model.strings.batchEntryLine(entry), systemImage: symbol(entry.outcome))
                            .font(.caption)
                            .foregroundStyle(color(entry.outcome))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxHeight: 110)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func symbol(_ outcome: BatchOutcome) -> String {
        switch outcome {
        case .opened: "arrow.up.forward.app"
        case .checkedOut: "checkmark.circle"
        case .createdButNotOpened: "exclamationmark.circle"
        case .failed: "xmark.octagon"
        }
    }

    private func color(_ outcome: BatchOutcome) -> Color {
        switch outcome {
        case .opened, .checkedOut: .secondary
        case .createdButNotOpened: .orange
        case .failed: .red
        }
    }
}

/// Review queue controls shown above the comparison while reviewing.
struct ReviewBar: View {
    @Environment(DarkroomViewModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            Label(model.strings.reviewProgressLine(model.reviewProgress), systemImage: "checklist")
                .font(.callout.monospacedDigit())
            if let item = model.currentReviewItem {
                Text("\(item.source.lastPathComponent) · #\(item.key.revision) · \(model.strings.reviewStatusTitle(item.status))")
                    .font(.caption)
                    .foregroundStyle(item.status == .sentBack ? Color.orange : Color.secondary)
            }
            Spacer()
            Group {
                Button { model.approveCurrent() } label: {
                    Label(model.strings.text("Approve"), systemImage: "checkmark.seal.fill")
                }
                .keyboardShortcut(.return, modifiers: .command)
                .tint(.green)
                Button { model.sendBackCurrent() } label: {
                    Label(model.strings.text("Send back"), systemImage: "arrow.uturn.backward.circle.fill")
                }
                .keyboardShortcut(.delete, modifiers: .command)
                .tint(.orange)
            }
            .disabled(model.currentReviewItem == nil)
            if model.currentReviewItem?.status == .sentBack {
                Button { Task { await model.reopenCurrentInEditor() } } label: {
                    Label(model.strings.text("Reopen in editor"), systemImage: "square.and.pencil")
                }
            }
            Button(model.strings.text("Done")) { model.stopReview() }
        }
        .buttonStyle(.bordered)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.08))
    }
}

struct StatusBar: View {
    let lines: StatusLines
    /// One thin line under the main area (always there, so nothing is lost when the sessions
    /// column is hidden). The full text is in the tooltip.
    var compact = false

    /// Shown with a warning icon unless the original was verified unchanged.
    private var originalIsUntouched: Bool { lines.isOriginalUntouched }

    var body: some View {
        if compact { compactLine } else { full }
    }

    private var compactLine: some View {
        HStack(spacing: 10) {
            Text(lines.primary).lineLimit(1).truncationMode(.tail)
            if let original = lines.original {
                Label(original, systemImage: originalIsUntouched ? "checkmark.shield" : "exclamationmark.triangle.fill")
                    .lineLimit(1)
                    .foregroundStyle(originalIsUntouched ? Color.secondary : Color.orange)
            }
            if let info = lines.info {
                Label(info, systemImage: "info.circle").lineLimit(1).foregroundStyle(.secondary)
            }
            if let notice = lines.notice {
                Label(notice, systemImage: "exclamationmark.octagon").lineLimit(1).foregroundStyle(.red)
            }
            Spacer(minLength: 0)
        }
        .font(.caption)
        .help([lines.primary, lines.original, lines.info, lines.notice].compactMap { $0 }.joined(separator: "\n"))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }

    private var full: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(lines.primary)
                .font(.callout)
            if let original = lines.original {
                Label(original, systemImage: originalIsUntouched ? "checkmark.shield" : "exclamationmark.triangle.fill")
                    .font(.caption.weight(originalIsUntouched ? .regular : .semibold))
                    .foregroundStyle(originalIsUntouched ? Color.secondary : Color.orange)
            }
            if let notice = lines.notice {
                Label(notice, systemImage: "exclamationmark.octagon")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

/// Renders the original with a look off the main thread (preview size), then shows it.
struct LookPreview: View {
    let url: URL
    let style: LookStyle
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: "\(url.path)|\(style.rawValue)") {
            image = nil
            let url = url, style = style
            let rendered = await Task.detached(priority: .userInitiated) {
                LookRenderer().renderPreview(url, style: style)
            }.value
            image = rendered.map { NSImage(cgImage: $0, size: .zero) }
        }
    }
}

/// Decodes off the main thread, then shows the image.
struct AsyncImageView: View {
    let url: URL
    let maxPixelSize: Int
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: "\(url.path)|\(maxPixelSize)") {
            let url = url, size = maxPixelSize
            // A cached image shows at once; otherwise decode off the main thread (and cache it).
            if let cached = ImageThumbnailer.cachedImage(at: url, maxPixelSize: size) {
                image = NSImage(cgImage: cached, size: .zero)
                return
            }
            image = nil
            let decoded = await Task.detached(priority: .userInitiated) {
                ImageThumbnailer.image(at: url, maxPixelSize: size)
            }.value
            image = decoded.map { NSImage(cgImage: $0, size: .zero) }
        }
    }
}
