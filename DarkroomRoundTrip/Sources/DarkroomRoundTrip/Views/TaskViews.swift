import AppKit
import DarkroomCore
import SwiftUI

/// Lightroom and Capture One samples of each photo side by side. Separate from the
/// original-vs-edit review. Each engine is judged on its own.
struct DualReviewView: View {
    @Environment(DarkroomViewModel.self) private var model

    var body: some View {
        if let snapshot = model.dualReview {
            VStack(spacing: 0) {
                HStack {
                    Text(model.strings.dualProgressLine(snapshot)).font(.callout.monospacedDigit())
                    Spacer()
                    Button(model.strings.text("Refresh")) { Task { await model.refreshDualReview() } }
                    Button(model.strings.text("Done")) { model.closeDualReview() }
                        .keyboardShortcut(.cancelAction)
                }
                .padding(12)
                Divider()
                HStack(spacing: 0) {
                    List(snapshot.items, selection: Bindable(model).dualSelection) { item in
                        HStack {
                            Text(item.packagedName).lineLimit(1)
                            Spacer()
                            if item.bothSatisfied { Image(systemName: "checkmark.seal.fill").foregroundStyle(.green) }
                        }
                        .tag(item.packagedName)
                    }
                    .frame(width: 200)
                    if let item = model.dualSelectedItem {
                        HStack(spacing: 12) {
                            EngineSidePanel(side: item.lightroom)
                            EngineSidePanel(side: item.captureOne)
                        }
                        .padding(12)
                    }
                }
            }
            .frame(minWidth: 1000, minHeight: 640)
        }
    }
}

struct EngineSidePanel: View {
    @Environment(DarkroomViewModel.self) private var model
    let side: DualReviewSnapshot.Side
    @State private var showingRedo = false
    @State private var note = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(side.engine.displayName).font(.headline)
                Text(DualReviewLogic.versionName(side.track.currentVersion)).font(.caption.monospacedDigit())
                Spacer()
                Text(model.strings.dualStatusTitle(side.status))
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(tint.opacity(0.18), in: Capsule())
                    .foregroundStyle(tint)
            }
            ZStack {
                Color.black
                if let sample = side.sample {
                    AsyncImageView(url: sample, maxPixelSize: 1600).padding(6)
                } else {
                    Label(model.strings.dualMissingSample(side), systemImage: "photo.badge.exclamationmark")
                        .font(.callout).foregroundStyle(.white.opacity(0.8)).padding()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let previous = side.previousSample {
                HStack {
                    AsyncImageView(url: previous, maxPixelSize: 240).frame(width: 80, height: 56)
                    Text(model.strings.text("Previous version")).font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(Array(side.track.history.enumerated()), id: \.offset) { _, event in
                Text(model.strings.dualHistoryLine(event)).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button(model.strings.text("Satisfied")) { Task { await model.approveDual(side.engine) } }
                    .tint(.green)
                    .disabled(side.sample == nil || side.status == .satisfied)
                Button(model.strings.text("Redo…")) { note = ""; showingRedo = true }
                    .tint(.orange)
                    .disabled(side.sample == nil)
            }
            .buttonStyle(.borderedProminent)
        }
        .sheet(isPresented: $showingRedo) {
            VStack(alignment: .leading, spacing: 10) {
                Text(model.strings.text("What must be redone?")).font(.headline)
                TextEditor(text: $note).frame(width: 380, height: 110).border(.separator)
                HStack {
                    Spacer()
                    Button(model.strings.text("Cancel")) { showingRedo = false }
                    Button(model.strings.text("Request new version")) {
                        let text = note
                        showingRedo = false
                        Task { await model.requestDualRedo(side.engine, note: text) }
                    }
                    .disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(16)
        }
    }

    private var tint: Color {
        switch side.status {
        case .pendingGeneration: .secondary
        case .pendingReview: .blue
        case .satisfied: .green
        case .needsRedo: .orange
        case .needsRecheck: .purple
        }
    }
}

/// An existing task opened from disk: which task it is, missing copies, and per photo the
/// mark, scene, both engines' review state and version, and the share decision.
struct OpenedTaskView: View {
    @Environment(DarkroomViewModel.self) private var model

    var body: some View {
        if let task = model.openedTask {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(model.strings.taskCandidateTitle(task.location.selected)).font(.headline)
                        Spacer()
                        if task.location.siblings.count > 1 {
                            Menu(model.strings.text("Other tasks")) {
                                ForEach(task.location.siblings, id: \.root) { candidate in
                                    Button(model.strings.taskCandidateTitle(candidate)) {
                                        Task { await model.switchOpenedTask(to: candidate.root) }
                                    }
                                    .disabled(candidate.root == task.root)
                                }
                            }
                            .fixedSize()
                        }
                        Button(model.strings.text("Refresh")) { Task { await model.refreshOpenedTask() } }
                        Button(model.strings.text("Close Task")) { model.closeOpenedTask() }
                    }
                    Text(model.strings.taskLocationLine(task.location))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                    if let file = task.taskFile {
                        Text(model.strings.taskRevisionLine(file)).font(.caption).foregroundStyle(.secondary)
                    }
                    if let counts = task.counts {
                        Label(model.strings.taskCountLine(counts), systemImage: counts.isConsistent ? "number" : "exclamationmark.triangle.fill")
                            .font(.caption).foregroundStyle(counts.isConsistent ? Color.secondary : Color.orange)
                    }
                    Label(model.strings.taskCopiesLine(task),
                          systemImage: task.missingCopyCount == 0 ? "checkmark.circle" : "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(task.missingCopyCount == 0 ? Color.secondary : Color.orange)
                    ForEach(problems(task), id: \.self) { line in
                        Label(line, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                    }
                }
                .padding(12)
                Divider()
                HStack(spacing: 0) {
                    List(task.photos, selection: Bindable(model).openedTaskSelection) { photo in
                        OpenedTaskRow(photo: photo).tag(photo.packagedName)
                    }
                    .frame(minWidth: 360, idealWidth: 420)
                    ZStack {
                        Color.black
                        if let photo = model.openedTaskSelectedPhoto {
                            if let preview = photo.preview {
                                AsyncImageView(url: preview, maxPixelSize: 2048).padding(16)
                            } else {
                                Label(model.strings.taskMissingCopy(photo), systemImage: "photo.badge.exclamationmark")
                                    .foregroundStyle(.white.opacity(0.8))
                            }
                        }
                    }
                }
            }
        }
    }

    private func problems(_ task: OpenedTask) -> [String] {
        var lines: [String] = []
        if !task.missingManifests.isEmpty { lines.append(model.strings.taskMissingManifests(task.missingManifests)) }
        if let error = task.taskFileError { lines.append(model.strings.taskFileUnavailable(error)) }
        if let error = task.reviewError { lines.append(model.strings.taskReviewUnavailable(error)) }
        if let error = task.shareError { lines.append(model.strings.taskShareUnavailable(error)) }
        return lines
    }
}

struct OpenedTaskRow: View {
    @Environment(DarkroomViewModel.self) private var model
    let photo: OpenedTaskPhoto

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                Color.secondary.opacity(0.15)
                if let preview = photo.preview {
                    AsyncImageView(url: preview, maxPixelSize: 160)
                } else {
                    Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.orange)
                }
            }
            .frame(width: 56, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(photo.packagedName).lineLimit(1)
                    Text(model.strings.markTitle(photo.mark)).font(.caption).foregroundStyle(.secondary)
                    if let label = photo.label {
                        Text(model.strings.sceneTitle(label)).font(.caption).foregroundStyle(.secondary)
                    }
                    if let share = photo.share {
                        Text(model.strings.shareScopeTitle(share.scope)).font(.caption).foregroundStyle(.blue)
                    }
                }
                if photo.isMissingCopy {
                    Text(model.strings.taskMissingCopy(photo)).font(.caption).foregroundStyle(.orange)
                }
                HStack(spacing: 10) {
                    ForEach(DarkroomEngine.allCases, id: \.self) { engine in
                        if let side = photo.side(engine) {
                            Text(model.strings.taskEngineLine(side)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}

/// Share page of a task: four scope buttons per photo (one click saves), the engine/version
/// outputs that go into the package, and a confirmed "Create Share Package".
struct TaskShareView: View {
    @Environment(DarkroomViewModel.self) private var model

    var body: some View {
        if let snapshot = model.taskShare {
            VStack(spacing: 0) {
                HStack {
                    Text(model.strings.taskShareSummaryLine(snapshot.summary)).font(.callout.monospacedDigit())
                    Spacer()
                    Button(model.strings.text("Create Share Package…")) { model.requestTaskShareBuild() }
                        .buttonStyle(.borderedProminent)
                    Button(model.strings.text("Done")) { model.closeTaskShare() }
                        .keyboardShortcut(.cancelAction)
                }
                .padding(12)
                if let result = model.lastTaskShare {
                    Text(model.strings.taskShareCreatedLine(result))
                        .font(.caption).foregroundStyle(.green)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12).padding(.bottom, 8)
                }
                Divider()
                List(snapshot.items) { item in
                    TaskShareRow(item: item)
                }
            }
            .frame(minWidth: 860, minHeight: 560)
            .confirmationDialog(
                model.taskSharePendingConfirmation.map(model.strings.taskShareConfirmTitle) ?? "",
                isPresented: Binding(get: { model.taskSharePendingConfirmation != nil },
                                     set: { if !$0 { model.cancelTaskShareBuild() } })
            ) {
                Button(model.strings.text("Create")) { Task { await model.confirmTaskShareBuild() } }
                Button(model.strings.text("Cancel"), role: .cancel) { model.cancelTaskShareBuild() }
            }
        }
    }
}

struct TaskShareRow: View {
    @Environment(DarkroomViewModel.self) private var model
    let item: TaskShareItem

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(item.packagedName).font(.headline).lineLimit(1)
                Spacer()
                ForEach(ShareScope.allCases, id: \.self) { scope in
                    let current = scope == item.scope
                    Button(model.strings.shareScopeTitle(scope)) {
                        Task { await model.setShareScope(item.packagedName, scope) }
                    }
                    .buttonStyle(.bordered)
                    .tint(current ? .accentColor : nil)
                    .background(current ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    .fontWeight(current ? .semibold : .regular)
                }
            }
            HStack(spacing: 10) {
                if item.candidates.isEmpty {
                    Text(model.strings.shareSourceTitle(.none)).font(.caption).foregroundStyle(.secondary)
                }
                ForEach(item.candidates, id: \.relativePath) { candidate in
                    Toggle(model.strings.shareCandidateTitle(candidate), isOn: Binding(
                        get: { item.outputs.contains(candidate) },
                        set: { _ in Task { await model.toggleShareOutput(item.packagedName, candidate.relativePath) } }
                    ))
                    .toggleStyle(.checkbox)
                    .help(candidate.relativePath)
                }
                Spacer()
                Text(model.strings.shareSourceTitle(item.source)).font(.caption).foregroundStyle(.secondary)
                Button(model.strings.text("Restore default")) { Task { await model.resetShareOutputs(item.packagedName) } }
                    .disabled(item.source != .manual)
            }
            .disabled(!item.scope.isShareable)
            .opacity(item.scope.isShareable ? 1 : 0.5)
        }
        .padding(.vertical, 4)
    }
}

/// Two-engine review: explanation and recent task packages first; the folder picker is secondary.
struct ReviewLauncherView: View {
    @Environment(DarkroomViewModel.self) private var model
    let choose: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.strings.text("Two-engine review")).font(.title3.weight(.semibold))
            Text(model.strings.text("Compare the Lightroom and Capture One results of a task side by side, mark each engine satisfied or ask for a redo with a note. Open one of your recent task packages below."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            let recent = model.recentTaskPackages
            if recent.isEmpty {
                Text(model.strings.text("No recent task packages yet. Create one with “Task Packages…”, or choose a task folder."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 6) {
                    ForEach(recent) { package in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(package.name).font(.callout.weight(.semibold)).lineLimit(1)
                                Text(package.root.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer()
                            if let date = package.createdAt {
                                Text(model.strings.taskDate(date)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            Button(model.strings.text("Open")) {
                                model.isShowingReviewLauncher = false
                                Task { await model.openDualReview(packageRoot: package.root) }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .cardStyle(tint: nil, highlighted: false)
                    }
                }
            }
            HStack {
                Button(model.strings.text("Choose Another Task Folder…"), action: choose)
                Spacer()
                Button(model.strings.text("Cancel")) { model.isShowingReviewLauncher = false }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(18)
        .frame(width: 560)
    }
}
