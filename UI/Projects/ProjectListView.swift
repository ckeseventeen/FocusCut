import SwiftUI
import UniformTypeIdentifiers

/// 工程库首页（大图卡片画廊）：支持新建录制、拖拽导入视频/音频/图片、搜索、重命名与移至废纸篓。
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
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(model.importStatusText ?? "正在导入外部素材…").font(.callout)
                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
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
                emptyHeroView
            } else if filteredProjects.isEmpty {
                ContentUnavailableView.search(text: searchQuery)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                galleryScrollView
            }
        }
        .frame(minWidth: tokens.metrics.projectListWidth, minHeight: 480)
        .background(tokens.palette.windowBackground)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.accentColor, lineWidth: 3)
                    .padding(8)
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
        .alert("重命名工程", isPresented: Binding(
            get: { renamingProject != nil },
            set: { if !$0 { renamingProject = nil } }
        )) {
            TextField("工程名称", text: $renameDraft)
            Button("确定") {
                if let renamingProject { model.rename(renamingProject, to: renameDraft) }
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
                if let projectToDelete { model.remove(projectToDelete.id) }
                projectToDelete = nil
            }
            Button("取消", role: .cancel) { projectToDelete = nil }
        } message: {
            if let projectToDelete {
                Text("“\(projectToDelete.name)”将被移到废纸篓，可在访达废纸篓中恢复。")
            }
        }
    }

    private var emptyHeroView: some View {
        ContentUnavailableView {
            Label("开始创作你的第一条成片", systemImage: "film.stack")
        } description: {
            Text("拖入任意视频 / 音频 / 图片即可直接剪辑，或新建多轨高清录屏。")
        } actions: {
            Button("开始录制", systemImage: "record.circle") {
                model.onStartFirstRecording?()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            Button("导入外部素材…", systemImage: "square.and.arrow.down") {
                model.onImportMedia?()
            }
            .buttonStyle(.bordered)
            .controlSize(.large)

            Button("打开已有工程…", systemImage: "folder") {
                model.onOpenProjectFromDisk?()
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var galleryScrollView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("最近工程（\(filteredProjects.count)）")
                            .font(.title2.weight(.semibold))
                        Text("双击卡片进入剪辑台 · 拖入视频/音频/图片直接新建工程")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("开始录制", systemImage: "record.circle.fill") {
                        model.onStartFirstRecording?()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    Button("导入素材", systemImage: "square.and.arrow.down") {
                        model.onImportMedia?()
                    }
                    .buttonStyle(.bordered)
                }

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 250, maximum: 340), spacing: 16)],
                    spacing: 16
                ) {
                    ForEach(filteredProjects) { project in
                        interactiveCard(project)
                    }
                }
            }
            .padding(24)
        }
    }

    private func interactiveCard(_ project: ProjectSummary) -> some View {
        projectCard(project)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { openOrRecover(project) }
            .contextMenu {
                Button(project.state == .ready ? "打开" : "恢复并打开") {
                    openOrRecover(project)
                }
                Button("重命名…") {
                    renameDraft = project.name
                    renamingProject = project
                }
                if project.packageURL != nil {
                    Button("在访达中显示") { model.reveal(project) }
                }
                Divider()
                Button("移到废纸篓", role: .destructive) { projectToDelete = project }
            }
    }

    private var screenshotContent: some View {
        Group {
            if model.isEmpty {
                VStack(spacing: 16) {
                    Image(systemName: "film.stack")
                        .font(.system(size: 46))
                        .foregroundStyle(.secondary)
                    Text("开始创作你的第一条成片").font(.title2.weight(.semibold))
                    Text("录制屏幕或拖入视频/音频/图片后，工程卡片会展示在这里。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    HStack(spacing: 12) {
                        Button("开始录制", systemImage: "record.circle") { model.onStartFirstRecording?() }
                            .buttonStyle(.borderedProminent)
                        Button("导入素材", systemImage: "square.and.arrow.down") { model.onImportMedia?() }
                            .buttonStyle(.bordered)
                    }
                }
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text("最近工程（\(model.projects.count)）").font(.title3.weight(.semibold))
                        Spacer()
                        Button("开始录制", systemImage: "record.circle.fill") { model.onStartFirstRecording?() }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                        Button("导入素材", systemImage: "square.and.arrow.down") { model.onImportMedia?() }
                            .buttonStyle(.bordered)
                    }
                    HStack(alignment: .top, spacing: 16) {
                        ForEach(model.projects.prefix(3)) { project in
                            projectCard(project)
                        }
                    }
                }
                .padding(22)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    private func projectCard(_ project: ProjectSummary) -> some View {
        let isReady = project.state == .ready
        return VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: isReady
                                ? [Color(hex: 0x1E293B), Color(hex: 0x0F172A)]
                                : [Color(hex: 0x451A03), Color(hex: 0x291509)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay {
                        Image(systemName: isReady ? "film.stack" : "exclamationmark.triangle.fill")
                            .font(.system(size: 28, weight: .medium))
                            .foregroundStyle(isReady ? Color.white.opacity(0.72) : Color.orange)
                    }
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)

                Text(Timecode.duration(us: project.durationUs))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.68))
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .padding(8)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(project.name)
                        .font(.headline)
                        .lineLimit(1)
                    if !isReady {
                        StatusBadge(text: "待恢复", color: .orange)
                    }
                }
                HStack(spacing: 10) {
                    Label("\(project.trackCount) 轨", systemImage: "rectangle.stack")
                    Text(Timecode.readableTimestamp(project.createdAt))
                        .lineLimit(1)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Button(isReady ? "打开剪辑" : "恢复工程", systemImage: isReady ? "arrow.up.right.square" : "arrow.clockwise") {
                    openOrRecover(project)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Spacer(minLength: 0)

                Button {
                    projectToDelete = project
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("移到废纸篓")
            }
        }
        .padding(12)
        .background(tokens.palette.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: tokens.radii.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: tokens.radii.card, style: .continuous)
                .stroke(tokens.palette.border, lineWidth: 0.75)
        )
    }

    private var filteredProjects: [ProjectSummary] {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return model.projects }
        return model.projects.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
    }

    private func openOrRecover(_ project: ProjectSummary) {
        if project.state == .ready { model.open(project) }
        else { model.recover(project) }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        DropFileURLReader.handleDrop(providers: providers) { dropped in
            model.drop(dropped)
        }
    }
}

private struct ProjectDropTargetModifier: ViewModifier {
    let isEnabled: Bool
    @Binding var isTargeted: Bool
    let onDropProviders: ([NSItemProvider]) -> Bool

    func body(content: Content) -> some View {
        if isEnabled { content.onDrop(of: [.fileURL], isTargeted: $isTargeted, perform: onDropProviders) }
        else { content }
    }
}

private struct ProjectSearchModifier: ViewModifier {
    let isEnabled: Bool
    @Binding var query: String

    func body(content: Content) -> some View {
        if isEnabled { content.searchable(text: $query, prompt: "搜索工程名称") }
        else { content }
    }
}
