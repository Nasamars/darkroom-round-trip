import AppKit
import DarkroomCore
import SwiftUI

struct ContentView: View {
    @Environment(DarkroomViewModel.self) private var model

    var body: some View {
        NavigationSplitView(columnVisibility: Binding(
            get: { model.sidebar.isVisible ? .all : .detailOnly },
            set: { model.setSidebarVisible($0 != .detailOnly) }
        )) {
            List(selection: Bindable(model).selection) {
                if !model.images.isEmpty {
                    Section(model.strings.text("Content")) {
                        ForEach(ContentCategory.allCases, id: \.self) { category in
                            SidebarRow(title: model.strings.categoryTitle(category), symbol: category.symbolName,
                                       count: model.categoryCounts[category] ?? 0, tint: nil,
                                       isCurrent: model.contentCategory == category) { model.contentCategory = category }
                        }
                    }
                    Section(model.strings.text("Progress")) {
                        let progress = model.cullProgress
                        SidebarRow(title: model.strings.markTitle(.keep), symbol: "circle.fill", count: progress.kept, tint: .green,
                                   isCurrent: model.filter == .keep) { model.filter = model.filter == .keep ? .all : .keep }
                        SidebarRow(title: model.strings.markTitle(.alternate), symbol: "circle.fill", count: progress.alternates,
                                   tint: .orange, isCurrent: model.filter == .alternate) {
                            model.filter = model.filter == .alternate ? .all : .alternate
                        }
                        SidebarRow(title: model.strings.markTitle(.reject), symbol: "circle.fill", count: progress.rejected, tint: .red,
                                   isCurrent: model.filter == .reject) { model.filter = model.filter == .reject ? .all : .reject }
                    }
                }
                Section(model.strings.text("Sessions")) {
                    if model.trackedSessionsSorted.isEmpty {
                        Text(model.strings.text("No sessions yet. Edit a copy (⌘E) to start one."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(model.trackedSessionsSorted, id: \.source) { tracked in
                        PhotoRow(url: tracked.source, badge: model.strings.badge(for: tracked),
                                 isWarning: !tracked.original.isUntouched)
                            .tag(tracked.source)
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 240)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            if model.openedTask != nil {
                VStack(spacing: 0) {
                    OpenedTaskView()
                    Divider()
                    StatusBar(lines: model.statusLines)
                }
            } else {
                mainDetail
            }
        }
        .toolbar { toolbarContent }
        .sheet(isPresented: Binding(get: { model.dualReview != nil }, set: { if !$0 { model.closeDualReview() } }),
               onDismiss: { Task { await model.refreshOpenedTask() } }) {
            DualReviewView().environment(model)
        }
        .sheet(isPresented: Bindable(model).isShowingReviewLauncher) {
            ReviewLauncherView(choose: {
                model.isShowingReviewLauncher = false
                if let url = pickDirectory(message: model.strings.text("Open Task Package…")) {
                    Task { await model.openDualReview(packageRoot: url) }
                }
            })
            .environment(model)
        }
        .sheet(isPresented: Binding(get: { model.taskShare != nil }, set: { if !$0 { model.closeTaskShare() } }),
               onDismiss: { Task { await model.refreshOpenedTask() } }) {
            TaskShareView().environment(model)
        }
        .task {
            await model.restoreSessions()
            model.startMonitoring()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.pollOnce() }
        }
        .confirmationDialog(
            model.pendingBuildConfirmation.map(model.strings.taskBuildConfirmTitle) ?? "",
            isPresented: Binding(get: { model.pendingBuildConfirmation != nil }, set: { if !$0 { model.cancelBuildScope() } })
        ) {
            Button(model.strings.text("Continue…")) { continueBuild() }
            Button(model.strings.text("Cancel"), role: .cancel) { model.cancelBuildScope() }
        }
        .confirmationDialog(
            model.pendingTrash.map(model.strings.trashConfirmTitle) ?? "",
            isPresented: Binding(get: { model.pendingTrash != nil }, set: { if !$0 { model.cancelTrashRejects() } })
        ) {
            Button(model.strings.text("Move to Trash"), role: .destructive) { Task { await model.confirmTrashRejects() } }
            Button(model.strings.text("Cancel"), role: .cancel) { model.cancelTrashRejects() }
        }
        .alert(
            "Darkroom Round-Trip",
            isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
        ) {
            Button(model.strings.text("OK")) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var mainDetail: some View {
            VStack(spacing: 0) {
                if model.isReviewing {
                    ReviewBar()
                    Divider()
                }
                if let report = model.batchReport {
                    BatchReportPanel(report: report)
                    Divider()
                }
                if let result = model.shareResult {
                    ShareResultPanel(result: result)
                    Divider()
                }
                if !model.images.isEmpty {
                    CullingHeader()
                    Divider()
                }
                HStack(spacing: 0) {
                ZStack {
                    Color.black
                    if let tracked = model.selectedSession, model.comparison.isActive {
                        ComparisonCanvas(
                            original: tracked.source,
                            edited: tracked.workingCopyURL,
                            revision: tracked.revision
                        )
                    } else if let selection = model.selection, let look = model.previewLook {
                        LookPreview(url: selection, style: look)
                            .padding(16)
                    } else if let selection = model.selection {
                        AsyncImageView(url: selection, maxPixelSize: 2048)
                            .padding(16)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if let selection = model.selection, model.images.contains(selection) {
                        PreviewMarkBadge(mark: model.mark(of: selection))
                    }
                }
                // The photo gives way first when the window narrows.
                .frame(minWidth: 240, maxWidth: .infinity, maxHeight: .infinity)
                .layoutPriority(0)
                if !model.images.isEmpty {
                    Divider()
                    InspectorPanel()
                        .frame(width: InspectorPanel.width)
                        .layoutPriority(1)
                }
                }
                if !model.images.isEmpty {
                    Divider()
                    switch model.browseMode {
                    case .stacks: StacksBrowser()
                    case .strip: Filmstrip()
                    }
                }
                Divider()
                StatusBar(lines: model.statusLines, compact: true)
            }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
            ToolbarItem(placement: .navigation) {
                Button { model.toggleSidebar() } label: {
                    Label(model.strings.text(model.sidebar.isVisible ? "Hide Sessions" : "Show Sessions"),
                          systemImage: "sidebar.left")
                }
                .help(model.strings.text(model.sidebar.isVisible ? "Hide Sessions" : "Show Sessions"))
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button(action: chooseFolder) {
                    Label(model.strings.text("Open Folder"), systemImage: "folder")
                }
                Button(action: chooseTask) {
                    Label(model.strings.text("Open Task…"), systemImage: "tray.full")
                }
                Button {
                    Task { await model.checkOutSelection() }
                } label: {
                    if model.selectedPhotos.count > 1 {
                        Label(String(format: model.strings.text("Edit %ld Copies"), model.selectedPhotos.count),
                              systemImage: "square.stack.3d.down.right")
                    } else {
                        Label(model.strings.text("Edit a Copy"), systemImage: "square.and.pencil")
                    }
                }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(!model.canCheckOut || model.isBatchRunning)
                Toggle(isOn: Binding(get: { model.comparison.isActive }, set: { _ in model.toggleComparison() })) {
                    Label(model.strings.text("Compare"), systemImage: "rectangle.split.2x1")
                }
                .disabled(!model.canCompare)
                Menu {
                    Button(model.strings.text(model.revisionDraft == nil ? "Task Packages…" : "Create Revision…"),
                           action: choosePackageFolder)
                    if model.revisableTask != nil {
                        Button(model.strings.text("New Revision…")) { model.startRevision() }
                    }
                    if model.revisionDraft != nil {
                        Button(model.strings.text("Cancel Revision")) { model.cancelRevision() }
                    }
                } label: {
                    Label(model.strings.text(model.revisionDraft == nil ? "Task Packages…" : "Create Revision…"),
                          systemImage: "shippingbox")
                } primaryAction: {
                    choosePackageFolder()
                }
                .disabled(model.images.isEmpty || model.isBuildingPackages)
                Button(action: openEngineReview) {
                    Label(model.strings.text("Engine Review…"), systemImage: "rectangle.split.2x1.fill")
                }
                Button(action: openTaskShare) {
                    Label(model.strings.text("Share Task…"), systemImage: "person.2.crop.square.stack")
                }
                // Design review item 1: the task workflow stays in front; the single-photo round trip
                // (editor, review of edits, exports, looks) is grouped here.
                Menu {
                    Picker(model.strings.text("Editor"), selection: Bindable(model).editorID) {
                        ForEach(DarkroomViewModel.editorIDs, id: \.self) { id in
                            Text(model.strings.editorTitle(id)).tag(id)
                        }
                    }
                    Button(String(format: model.strings.text("Edit Review %ld"), model.reviewProgress.pending)) {
                        model.isReviewing ? model.stopReview() : model.startReview()
                    }
                    .disabled(model.reviewItems.isEmpty)
                    Divider()
                    Button(model.strings.text("Export…"), action: chooseExportFolder).disabled(!model.canExport)
                    Button(model.strings.text("Export by Date…"), action: chooseShareFolder).disabled(!model.canShare)
                    Divider()
                    Picker(model.strings.text("Look"), selection: Bindable(model).previewLook) {
                        Text(model.strings.lookTitle(nil)).tag(LookStyle?.none)
                        ForEach(LookStyle.allCases, id: \.self) { style in
                            Text(model.strings.lookTitle(style)).tag(LookStyle?.some(style))
                        }
                    }
                    .disabled(model.selection == nil || model.comparison.isActive)
                    Button(model.strings.text("Export Look…"), action: chooseLookExportFolder).disabled(!model.canExportLook)
                } label: {
                    Label(model.strings.text("More"), systemImage: "ellipsis.circle")
                }
            }
    }

    /// Selects root, task folder, a folder inside a task, or a task-manifest.json.
    private func chooseTask() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.message = model.strings.text("Open Task…")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await model.openTask(at: url) }
    }

    private func chooseFolder() {
        guard let url = pickDirectory(message: model.strings.text("Photos are only read. Edits happen on copies.")) else { return }
        Task { await model.open(folder: url) }
    }

    private func chooseExportFolder() {
        guard let url = pickDirectory(message: model.strings.text("Export…")) else { return }
        Task { await model.export(to: url) }
    }

    private func openEngineReview() {
        model.isShowingReviewLauncher = true
    }

    private func openTaskShare() {
        if let root = model.taskShareCandidateRoot {
            Task { await model.openTaskShare(packageRoot: root) }
        } else if let url = pickDirectory(message: model.strings.text("Open Task Package…")) {
            Task { await model.openTaskShare(packageRoot: url) }
        }
    }

    private func chooseShareFolder() {
        guard let url = pickDirectory(message: model.strings.text("Export by Date…")) else { return }
        Task { await model.buildSharePackage(in: url) }
    }

    /// Step 1: blockers or the scope confirmation (dialog). Step 2 (`continueBuild`) picks the folder.
    private func choosePackageFolder() {
        _ = model.requestBuildTask()
    }

    private func continueBuild() {
        guard model.confirmBuildScope() else { return }
        guard let url = pickDirectory(message: model.strings.text(model.revisionDraft == nil ? "Task Packages…" : "Create Revision…"),
                                      startingAt: model.revisionDefaultFolder) else { return }
        Task { await model.buildTaskPackages(in: url) }
    }

    private func chooseLookExportFolder() {
        guard let url = pickDirectory(message: model.strings.text("Export Look…")) else { return }
        Task { await model.exportLook(to: url) }
    }

    private func pickDirectory(message: String, startingAt directory: URL? = nil) -> URL? {
        let panel = NSOpenPanel()
        if let directory { panel.directoryURL = directory }
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = message
        return panel.runModal() == .OK ? panel.url : nil
    }
}
