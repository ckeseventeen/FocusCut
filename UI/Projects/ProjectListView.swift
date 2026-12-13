import SwiftUI
import UniformTypeIdentifiers

/// 原生工程库首页：支持拖拽导入视频/音频/图片、新建录制、打开已有工程包、在访达显示或删除。
struct ProjectListView: View {

    @Environment(\.designTokens) private var tokens
    @Environment(\.isOffscreenShot) private var isOffscreenShot
    @State private var projectToDelete: ProjectSummary?
    @State private var renamingProject: ProjectSummary?
    @State private var renameDraft = ""
    @State private var searchQuery = ""
    @State private var isDropTargeted = false

    let model: ProjectListModel

    init(model: ProjectListModel) {
        self.model = model
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.isImporting {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(model.importStatusText ?? "正在导入外部素材…")
                        .font(.callout)
                    Spacer()
                }
                .padding(.horizontal)
                .padding(.vertical, 10)
                .background(.quaternary.opacity(0.35))
                Divider()
            }

            if let errorMessage = model.errorMessage {
                HStack {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                    Spacer()
                    Button("知道了") { model.clearError() }
                        .buttonStyle(.bordered)
                }
                .padding()
                Divider()
            }

            if isOffscreenShot {
                screenshotContent
            } else if model.isEmpty {
                ContentUnavailableView {
                    Label("开始创建你的第一条成片", systemImage: "film.stack")
                } description: {
                    Text("直接把视频 / 音频 / 图片拖到这里，或点击下方按钮新建录制、导入外部素材。")
                } actions: {
                    Button("开始录制", systemImage: "record.circle") {
                        model.onStartFirstRecording?()
                    }
                    .buttonStyle(.borderedProminent)

                    Button("导入外部素材…", systemImage: "square.and.arrow.down") {
                        model.onImportMedia?()
                    }
                    .buttonStyle(.bordered)

                    Button("打开已有工程…", systemImage: "folder") {
                        model.onOpenProjectFromDisk?()
                    }
                    .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredProjects.isEmpty {
                ContentUnavailableView.search(text: searchQuery)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    Section("最近工程（\(filteredProjects.count)）· 支持拖入外部素材新建工程") {
                        ForEach(filteredProjects) { project in
                            projectRow(project)
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) {
                                    if project.state == .ready {
                                        model.open(project)
                                    } else {
                                        model.recover(project)
                                    }
                                }
                                .contextMenu {
                                    Button(project.state == .ready ? "打开" : "恢复并打开") {
                                        if project.state == .ready {
                                            model.open(project)
                                        } else {
                                            model.recover(project)
                                        }
                                    }
                                    Button("重命名…") {
                                        renameDraft = project.name
                                        renamingProject = project
                                    }
                                    if project.packageURL != nil {
                                        Button("在访达中显示") {
                                            model.reveal(project)
                                        }
                                    }
                                    Divider()
                                    Button("移到废纸篓", role: .destructive) {
                                        projectToDelete = project
                                    }
                                }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .frame(
            minWidth: tokens.metrics.projectListWidth,
            minHeight: 380
        )
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.accentColor, lineWidth: 3)
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .modifier(ProjectDropTargetModifier(
            isEnabled: !isOffscreenShot,
            isTargeted: $isDropTargeted,
            onDropProviders: handleDrop(providers:)
        ))
        .modifier(ProjectSearchModifier(
            isEnabled: !isOffscreenShot,
            query: $searchQuery
        ))
        .navigationTitle("FocusCut 工程库")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("新建录制", systemImage: "record.circle") {
                    model.onStartFirstRecording?()
                }
                Button("导入素材…", systemImage: "square.and.arrow.down") {
                    model.onImportMedia?()
                }
                .buttonStyle(.borderedProminent)
                Button("打开工程…", systemImage: "folder") {
                    model.onOpenProjectFromDisk?()
                }
            }
        }
        .alert(
            "重命名工程",
            isPresented: Binding(
                get: { renamingProject != nil },
                set: { if !$0 { renamingProject = nil } }
            )
        ) {
            TextField("工程名称", text: $renameDraft)
            Button("确定") {
                if let renamingProject {
                    model.rename(renamingProject, to: renameDraft)
                }
                renamingProject = nil
            }
            Button("取消", role: .cancel) { renamingProject = nil }
        } message: {
            Text("输入新的工程显示名称。")
        }
        .confirmationDialog(
            "移到废纸篓？",
            isPresented: Binding(
                get: { projectToDelete != nil },
                set: { if !$0 { projectToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("移到废纸篓", role: .destructive) {
                if let projectToDelete {
                    model.remove(projectToDelete.id)
                }
                projectToDelete = nil
            }
            Button("取消", role: .cancel) { projectToDelete = nil }
        } message: {
            if let projectToDelete {
                Text("“\(projectToDelete.name)”将被移到废纸篓，可在访达废纸篓中恢复。")
            }
        }
    }

    private var screenshotContent: some View {
        Group {
            if model.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "film.stack")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("还没有工程").font(.title3.weight(.semibold))
                    Text("录制内容或导入素材后，工程会显示在这里。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("导入素材", systemImage: "square.and.arrow.down") {
                        model.onImportMedia?()
                    }
                    .buttonStyle(.borderedProminent)
                    Button("开始录制", systemImage: "record.circle") {
                        model.onStartFirstRecording?()
                    }
                    .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text("最近工程（\(model.projects.count)）").font(.headline)
                    ForEach(model.projects) { project in
                        projectRow(project)
                        Divider()
                    }
                }
                .padding()
            }
        }
    }

    private func projectRow(_ project: ProjectSummary) -> some View {
        let isReady = project.state == .ready

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Label(project.name, systemImage: isReady ? "film" : "exclamationmark.triangle")
                        .font(.headline)
                        .lineLimit(1)
                    if !isReady {
                        Text("录制中断")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }

                HStack(spacing: 12) {
                    Label(Timecode.duration(us: project.durationUs), systemImage: "clock")
                    Label("\(project.trackCount) 轨", systemImage: "rectangle.stack")
                    Text(Timecode.readableTimestamp(project.createdAt))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Button(isReady ? "打开" : "恢复", systemImage: isReady ? "arrow.up.right.square" : "arrow.clockwise") {
                if isReady {
                    model.open(project)
                } else {
                    model.recover(project)
                }
            }
            .buttonStyle(.borderedProminent)

            Button("删除", systemImage: "trash", role: .destructive) {
                projectToDelete = project
            }
            .buttonStyle(.bordered)
        }
        .padding(.vertical, 6)
    }

    private var filteredProjects: [ProjectSummary] {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return model.projects }
        return model.projects.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        let fileTypeID = UTType.fileURL.identifier
        let matching = providers.filter { $0.hasItemConformingToTypeIdentifier(fileTypeID) }
        guard !matching.isEmpty else { return false }

        Task { @MainActor in
            var dropped: [URL] = []
            for provider in matching {
                let url = await withCheckedContinuation { (cont: CheckedContinuation<URL?, Never>) in
                    provider.loadItem(forTypeIdentifier: fileTypeID, options: nil) { item, _ in
                        if let data = item as? Data,
                           let str = String(data: data, encoding: .utf8),
                           let parsed = URL(string: str) {
                            cont.resume(returning: parsed)
                        } else if let parsed = item as? URL {
                            cont.resume(returning: parsed)
                        } else {
                            cont.resume(returning: nil)
                        }
                    }
                }
                if let url { dropped.append(url) }
            }
            if !dropped.isEmpty {
                model.drop(dropped)
            }
        }
        return true
    }
}

private struct ProjectDropTargetModifier: ViewModifier {
    let isEnabled: Bool
    @Binding var isTargeted: Bool
    let onDropProviders: ([NSItemProvider]) -> Bool

    func body(content: Content) -> some View {
        if isEnabled {
            content.onDrop(of: [.fileURL], isTargeted: $isTargeted, perform: onDropProviders)
        } else {
            content
        }
    }
}

private struct ProjectSearchModifier: ViewModifier {
    let isEnabled: Bool
    @Binding var query: String

    func body(content: Content) -> some View {
        if isEnabled {
            content.searchable(text: $query, prompt: "搜索工程名称")
        } else {
            content
        }
    }
}
