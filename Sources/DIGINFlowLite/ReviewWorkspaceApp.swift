import AppKit
import Darwin
import SwiftUI
import UniformTypeIdentifiers

// MARK: - App Entry Point (Pure macOS HIG)

@main
struct DIGINFlowLiteApp: App {
    @StateObject private var store = LiteReviewStore()
    @State private var showAboutSheet = false

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        WindowGroup {
            ReviewRootWindow(showAboutSheet: $showAboutSheet)
                .environmentObject(store)
                .frame(minWidth: 1060, minHeight: 660)
                .onAppear {
                    NSApplication.shared.activate(ignoringOtherApps: true)
                    if store.nasRootURL != nil {
                        Task { await store.refreshAll() }
                    }
                }
        }
        .defaultSize(width: 1360, height: 840)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("关于 FramePin") {
                    showAboutSheet = true
                }
            }
            CommandGroup(after: .newItem) {
                Button("上传成片 / 新版本…") {
                    store.showUploadSheet = true
                }
                .keyboardShortcut("u", modifiers: [.command])
                .disabled(store.nasRootURL == nil)

                Button("连接 / 切换 NAS 根目录…") {
                    store.chooseNASRoot()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            }
            CommandMenu("审片") {
                Button(store.showInspector ? "隐藏批注栏" : "显示批注栏") {
                    store.showInspector.toggle()
                }
                .keyboardShortcut("i", modifiers: [.command, .option])

                Divider()

                Button("下载当前视频到本地…") {
                    store.downloadActiveVideoToLocal()
                }
                .disabled(store.activeVersion == nil || store.isDownloading)

                Divider()

                Button("导出 DaVinci Resolve 标记 (CSV)…") {
                    store.exportMarkers(asFCPXML: false)
                }
                .disabled(store.activeVersion == nil)

                Button("导出 FCPXML 时间线标记…") {
                    store.exportMarkers(asFCPXML: true)
                }
                .disabled(store.activeVersion == nil)
            }
        }

        Settings {
            LiteAppSettingsView()
                .environmentObject(store)
        }
    }
}

// MARK: - Root NavigationSplitView + Native Inspector

struct ReviewRootWindow: View {
    @EnvironmentObject private var store: LiteReviewStore
    @Binding var showAboutSheet: Bool
    @StateObject private var draft = ReviewDraftState()
    @FocusState private var composerFocused: Bool

    @State private var newFolderParentURL: URL?
    @State private var showNewFolderSheet = false
    @State private var showApprovalPopover = false
    @State private var renameTarget: RenameTarget?
    @State private var trashTarget: TrashTarget?

    var body: some View {
        NavigationSplitView {
            ReviewSidebarView(
                onNewFolder: { parent in
                    newFolderParentURL = parent
                    showNewFolderSheet = true
                },
                onRenameFolder: { url in
                    renameTarget = .folder(url)
                },
                onTrashFolder: { url in
                    trashTarget = .folder(url)
                }
            )
            .navigationSplitViewColumnWidth(min: 230, ideal: 256, max: 320)
        } detail: {
            Group {
                if store.nasRootURL == nil {
                    NASOnboardingView()
                } else if store.activeVersion == nil {
                    EmptyFolderReviewView()
                } else {
                    VStack(spacing: 0) {
                        if store.isDownloading {
                            HStack(spacing: 10) {
                                ProgressView(value: store.downloadProgress)
                                    .frame(width: 140)
                                Text("正在下载到本地… \(Int(store.downloadProgress * 100))%")
                                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(.bar)
                            Divider()
                        } else if let status = store.statusBanner {
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Color(nsColor: .systemGreen))
                                Text(status)
                                    .font(.system(size: 11.5, weight: .medium))
                                Spacer()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(.bar)
                            Divider()
                        }

                        if store.activeStageTab == .video {
                            VideoReviewStageView(
                                player: store.player,
                                draft: draft,
                                onFocusComposer: {
                                    store.showInspector = true
                                    composerFocused = true
                                }
                            )
                        } else {
                            CoverVariantsStageView(
                                draft: draft,
                                onFocusComposer: {
                                    store.showInspector = true
                                    composerFocused = true
                                }
                            )
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .toolbar {
                ToolbarItemGroup(placement: .navigation) {
                    if let group = store.activeGroup, let version = store.activeVersion {
                        if store.videoGroups.count > 1 {
                            Menu {
                                ForEach(store.videoGroups) { item in
                                    Button {
                                        Task { await store.selectGroup(item) }
                                    } label: {
                                        HStack {
                                            Text(item.displayTitle)
                                            if item.id == group.id {
                                                Image(systemName: "checkmark")
                                            }
                                        }
                                    }
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(group.displayTitle)
                                        .font(.headline)
                                        .lineLimit(1)
                                    Text("(\(store.videoGroups.count)片)")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .menuStyle(.borderedButton)
                            .fixedSize()
                            .help("切换当前项目文件夹内的其他成片")
                        } else {
                            Text(group.displayTitle)
                                .font(.headline)
                                .lineLimit(1)
                        }

                        if group.versions.count > 1 {
                            Menu {
                                ForEach(group.versions) { ver in
                                    Button {
                                        Task { await store.switchVersion(ver) }
                                    } label: {
                                        HStack {
                                            Text("\(ver.versionLabel ?? "原版") · \(ver.filename)")
                                            if ver.id == version.id {
                                                Image(systemName: "checkmark")
                                            }
                                        }
                                    }
                                }
                            } label: {
                                Text(version.versionLabel ?? "原版")
                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            }
                            .menuStyle(.borderedButton)
                            .fixedSize()
                            .help("切换审片版本（保留当前时间码）")
                        } else if let label = version.versionLabel {
                            Text(label)
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5)
                                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.6)
                                )
                        }

                        Menu {
                            Button("下载当前视频到本地…") {
                                store.downloadActiveVideoToLocal()
                            }
                            .disabled(store.isDownloading)
                            Divider()
                            Button("重命名当前视频…") {
                                renameTarget = .video(version)
                            }
                            Button("在 Finder 中显示") {
                                NSWorkspace.shared.activateFileViewerSelecting([version.url])
                            }
                            Divider()
                            Button("移到废纸篓…", role: .destructive) {
                                trashTarget = .video(version)
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .menuStyle(.borderedButton)
                        .fixedSize()
                        .help("下载、重命名或删除当前视频")
                    } else if let folder = store.selectedFolderURL {
                        Text(folder.lastPathComponent)
                            .font(.headline)
                    } else {
                        Text("FramePin")
                            .font(.headline)
                    }
                }

                ToolbarItem(placement: .principal) {
                    if store.activeVersion != nil {
                        Picker("模式", selection: $store.activeStageTab) {
                            Text("成片审片").tag(ReviewStageTab.video)
                            Text(store.covers.isEmpty ? "封面方案" : "封面方案 (\(store.covers.count))")
                                .tag(ReviewStageTab.covers)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 200)
                    }
                }

                ToolbarItemGroup(placement: .primaryAction) {
                    if store.activeVersion != nil {
                        ApprovalSignOffButton(showPopover: $showApprovalPopover)

                        Button {
                            store.downloadActiveVideoToLocal()
                        } label: {
                            Label("下载视频", systemImage: "arrow.down.circle")
                        }
                        .disabled(store.isDownloading)
                        .help("下载当前审片视频到本地指定目录")
                    }

                    Button {
                        store.showUploadSheet = true
                    } label: {
                        Label("上传成片", systemImage: "arrow.up.circle")
                    }
                    .disabled(store.nasRootURL == nil)
                    .help("上传成片或新版本到公司 NAS (⌘U)")

                    Button {
                        Task { await store.refreshAll() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(store.nasRootURL == nil)
                    .help("刷新 NAS 目录与批注")

                    Button {
                        store.showInspector.toggle()
                    } label: {
                        Image(systemName: "sidebar.right")
                    }
                    .help("显示/隐藏批注栏 (⌥⌘I)")
                }
            }
            .inspector(isPresented: $store.showInspector) {
                ReviewInspectorColumn(draft: draft, composerFocused: $composerFocused)
                    .inspectorColumnWidth(min: 300, ideal: 335, max: 420)
            }
        }
        .navigationSplitViewStyle(.balanced)
        .sheet(isPresented: $showAboutSheet) {
            AboutDIGINFlowLiteSheet()
        }
        .sheet(isPresented: $store.showIdentitySheet) {
            IdentitySettingsSheet()
                .environmentObject(store)
        }
        .sheet(isPresented: $store.showUploadSheet) {
            UploadVersionSheet()
                .environmentObject(store)
        }
        .sheet(isPresented: $showNewFolderSheet) {
            NewNASFolderSheet(parentURL: newFolderParentURL)
                .environmentObject(store)
        }
        .sheet(item: $renameTarget) { target in
            RenameItemSheet(target: target)
                .environmentObject(store)
        }
        .alert(
            trashTarget?.alertTitle ?? "移到废纸篓？",
            isPresented: Binding(
                get: { trashTarget != nil },
                set: { if !$0 { trashTarget = nil } }
            )
        ) {
            Button("取消", role: .cancel) { trashTarget = nil }
            Button("移到废纸篓", role: .destructive) {
                guard let target = trashTarget else { return }
                switch target {
                case .folder(let url): store.trashFolder(url)
                case .video(let ver): store.trashVideo(ver)
                }
                trashTarget = nil
            }
        } message: {
            Text(trashTarget?.alertMessage ?? "")
        }
        .alert(
            "提示",
            isPresented: Binding(
                get: { store.errorMessage != nil },
                set: { if !$0 { store.errorMessage = nil } }
            )
        ) {
            Button("好") { store.errorMessage = nil }
        } message: {
            Text(store.errorMessage ?? "")
        }
        .onChange(of: store.selectedVersionID) { _, _ in
            draft.clearVideoDraft()
        }
    }
}

// MARK: - Left Sidebar (Native macOS List(.sidebar) with Flattened Rows — Zero Hit-Test Offset, Zero Jump)

private struct FlattenedFolderRow: Identifiable, Equatable {
    var id: String { url.path }
    let name: String
    let url: URL
    let depth: Int
    let hasChildren: Bool
    let isRoot: Bool
}

struct ReviewSidebarView: View {
    @EnvironmentObject private var store: LiteReviewStore
    let onNewFolder: (URL) -> Void
    let onRenameFolder: (URL) -> Void
    let onTrashFolder: (URL) -> Void

    @State private var expandedFolderPaths: Set<String> = []
    @State private var showLANSharePopover = false

    private var flatFolders: [FlattenedFolderRow] {
        guard let root = store.nasRootURL else { return [] }
        var rows: [FlattenedFolderRow] = [
            FlattenedFolderRow(
                name: root.lastPathComponent,
                url: root,
                depth: 0,
                hasChildren: false,
                isRoot: true
            )
        ]
        func walk(_ nodes: [NASFolderNode], depth: Int) {
            for node in nodes {
                let hasKids = !node.subfolders.isEmpty
                rows.append(
                    FlattenedFolderRow(
                        name: node.name,
                        url: node.url,
                        depth: depth,
                        hasChildren: hasKids,
                        isRoot: false
                    )
                )
                if hasKids && expandedFolderPaths.contains(node.id) {
                    walk(node.subfolders, depth: depth + 1)
                }
            }
        }
        walk(store.folderTree, depth: 1)
        return rows
    }

    var body: some View {
        List {
            if store.nasRootURL != nil {
                Section("项目文件夹") {
                    ForEach(flatFolders) { row in
                        let isSelected = store.selectedFolderURL == row.url
                        let isExpanded = expandedFolderPaths.contains(row.id)
                        let badge = store.folderBadges[row.url.path] ?? FolderBadgeSummary()

                        HStack(spacing: 4) {
                            if row.depth > 0 {
                                Spacer().frame(width: CGFloat((row.depth - 1) * 12))
                            }

                            if row.hasChildren {
                                Button {
                                    if isExpanded {
                                        expandedFolderPaths.remove(row.id)
                                    } else {
                                        expandedFolderPaths.insert(row.id)
                                    }
                                } label: {
                                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 16, height: 22)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            } else if !row.isRoot {
                                Spacer().frame(width: 16)
                            }

                            Button {
                                Task { await store.loadFolder(row.url) }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: row.isRoot ? "externaldrive.connected.to.line.below.fill" : "folder.fill")
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(isSelected ? .white : Color.accentColor)
                                    Text(row.name)
                                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                                        .foregroundStyle(isSelected ? .white : .primary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer(minLength: 4)

                                    // Compact folder status indicator: Approved pill OR Unresolved Red Dot
                                    if badge.isApproved {
                                        Text("已通过")
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .foregroundStyle(isSelected ? .white : Color(nsColor: .systemGreen))
                                            .padding(.horizontal, 5.5)
                                            .padding(.vertical, 1.5)
                                            .background(
                                                isSelected ? Color.white.opacity(0.22) : Color(nsColor: .systemGreen).opacity(0.14),
                                                in: Capsule()
                                            )
                                    } else if badge.hasUnresolved {
                                        Circle()
                                            .fill(Color(nsColor: .systemRed))
                                            .frame(width: 7.5, height: 7.5)
                                            .overlay(
                                                Circle().stroke(.white.opacity(isSelected ? 0.85 : 0), lineWidth: 1)
                                            )
                                    }
                                }
                                .padding(.horizontal, 7)
                                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                                .background(
                                    isSelected ? Color.accentColor : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        .listRowInsets(EdgeInsets(top: 1, leading: 6, bottom: 1, trailing: 6))
                        .contextMenu {
                            Button("在此目录下新建文件夹…") {
                                onNewFolder(row.url)
                            }
                            if !row.isRoot {
                                Button("重命名…") {
                                    onRenameFolder(row.url)
                                }
                            }
                            Button("在 Finder 中显示") {
                                NSWorkspace.shared.activateFileViewerSelecting([row.url])
                            }
                            if !row.isRoot {
                                Divider()
                                Button("移到废纸篓…", role: .destructive) {
                                    onTrashFolder(row.url)
                                }
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                VStack(spacing: 8) {
                    if let targetParent = store.selectedFolderURL ?? store.nasRootURL {
                        Button {
                            onNewFolder(targetParent)
                        } label: {
                            Label("新建项目文件夹", systemImage: "folder.badge.plus")
                                .font(.system(size: 12, weight: .medium))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }

                    Button {
                        store.showIdentitySheet = true
                    } label: {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(store.identity.role.badgeColor)
                                .frame(width: 26, height: 26)
                                .overlay(
                                    Text(store.identity.name.isEmpty ? "?" : String(store.identity.name.prefix(1)))
                                        .font(.system(size: 11.5, weight: .bold))
                                        .foregroundStyle(.white)
                                )
                            VStack(alignment: .leading, spacing: 1) {
                                Text(store.identity.name.isEmpty ? "未设置用户名" : store.identity.name)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .lineLimit(1)
                                Text(store.identity.name.isEmpty ? "点击设定身份" : store.identity.role.rawValue)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("切换身份")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 7)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.7)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("修改我的用户名与审片角色")

                    HStack(spacing: 8) {
                        Button("本机共享") {
                            showLANSharePopover.toggle()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                        .popover(isPresented: $showLANSharePopover, arrowEdge: .top) {
                            LocalLANSharePopover(sharedFolderURL: store.nasRootURL)
                        }

                        Button("切换目录…") {
                            store.chooseNASRoot()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
                .frame(height: ReviewLayoutMetrics.bottomDeckHeight)
                .background(.bar)
            }
        }
    }
}

// MARK: - Local Mac Temporary LAN Server Guide Popover

struct LocalLANSharePopover: View {
    let sharedFolderURL: URL?
    @State private var copied = false

    private var lanIP: String {
        LocalNetworkHelper.localIPv4Address() ?? "本机局域网IP"
    }

    private var smbAddress: String {
        if let folder = sharedFolderURL {
            return "smb://\(lanIP)/\(folder.lastPathComponent)"
        }
        return "smb://\(lanIP)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "network")
                    .foregroundStyle(Color.accentColor)
                Text("把本机 Mac 当作临时审片服务器")
                    .font(.headline)
            }

            Text("无需安装额外软件，开启 macOS 自带「文件共享」即可让局域网同事实时协同试用：")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                Text("1. 打开系统设置 → 文件共享，把当前审片目录设为「读与写」。")
                Text("2. 同事在 Finder 按 ⌘K（连接服务器），输入下方地址挂载：")
            }
            .font(.system(size: 11.5))

            HStack(spacing: 8) {
                Text(smbAddress)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.7)
                    )

                Button(copied ? "已复制" : "复制地址") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(smbAddress, forType: .string)
                    copied = true
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            Text("3. 同事打开 FramePin 选择挂载后的目录，设定各自用户名与角色即可实时同步批注与会签。")
                .font(.system(size: 11.5))

            HStack {
                Spacer()
                Button("打开系统「文件共享」设置…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Sharing-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(16)
        .frame(width: 390)
    }
}

enum LocalNetworkHelper {
    static func localIPv4Address() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var fallback: String?
        for ptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ptr.pointee.ifa_flags)
            guard (flags & (IFF_UP | IFF_RUNNING | IFF_LOOPBACK)) == (IFF_UP | IFF_RUNNING) else { continue }
            guard let addr = ptr.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }

            var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &hostBuffer, socklen_t(hostBuffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(cString: hostBuffer)
                let name = String(cString: ptr.pointee.ifa_name)
                if name == "en0" { return ip }
                if fallback == nil { fallback = ip }
            }
        }
        return fallback
    }
}

// MARK: - Dual-Track Multi-Editor Approval Sign-Off Popover

struct ApprovalSignOffButton: View {
    @EnvironmentObject private var store: LiteReviewStore
    @Binding var showPopover: Bool

    var body: some View {
        let summary = store.documentState.approvalSummary

        Button {
            showPopover.toggle()
        } label: {
            HStack(spacing: 6) {
                if summary.isFinalApproved {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(Color(nsColor: .systemGreen))
                    Text("已定稿")
                        .foregroundStyle(Color(nsColor: .systemGreen))
                } else {
                    Image(systemName: summary.isEditLeadApproved ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(summary.isEditLeadApproved ? Color(nsColor: .systemGreen) : .secondary)
                    Text("剪辑组")
                    Image(systemName: summary.isEditorialApproved ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(summary.isEditorialApproved ? Color(nsColor: .systemGreen) : .secondary)
                    Text(summary.approvedEditorialNames.isEmpty ? "编辑" : "编辑(\(summary.approvedEditorialNames.count))")
                }
            }
            .font(.system(size: 11.5, weight: .semibold))
        }
        .popover(isPresented: $showPopover, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("定稿会签状态")
                        .font(.headline)
                    Spacer()
                    if summary.isFinalApproved {
                        Label("双方已通过 · 定稿", systemImage: "checkmark.seal.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color(nsColor: .systemGreen))
                    } else {
                        Text("需剪辑组负责人 + 编辑侧同时通过")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                }

                Divider()

                ApprovalTrackSection(
                    title: "剪辑组负责人",
                    isApproved: summary.isEditLeadApproved,
                    records: summary.editLeadRecords
                )

                ApprovalTrackSection(
                    title: "编辑 / 编辑负责人（支持多人）",
                    isApproved: summary.isEditorialApproved,
                    records: summary.editorialRecords
                )

                Divider()

                if store.identity.role.canSignOff {
                    HStack {
                        Text("当前身份：\(store.identity.name)（\(store.identity.role.rawValue)）")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(store.currentUserApproved ? "撤销我的通过" : "我通过此版本") {
                            store.toggleCurrentUserApproval()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(store.currentUserApproved ? .secondary : Color(nsColor: .systemGreen))
                        .controlSize(.small)
                    }
                } else {
                    HStack {
                        Text("当前角色为「剪辑师」，切换为负责人或编辑后可签核。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("切换身份…") {
                            showPopover = false
                            store.showIdentitySheet = true
                        }
                        .controlSize(.small)
                    }
                }
            }
            .padding(16)
            .frame(width: 360)
        }
    }
}

private struct ApprovalTrackSection: View {
    let title: String
    let isApproved: Bool
    let records: [ReviewerApprovalRecord]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: isApproved ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isApproved ? Color(nsColor: .systemGreen) : .secondary)
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Text(isApproved ? "已通过" : "待通过")
                    .font(.system(size: 11))
                    .foregroundStyle(isApproved ? Color(nsColor: .systemGreen) : .secondary)
            }

            if records.isEmpty {
                Text("暂无签核记录")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .padding(.leading, 22)
            } else {
                ForEach(records) { rec in
                    HStack(spacing: 6) {
                        Text(rec.reviewerName)
                            .font(.system(size: 11.5, weight: .medium))
                        Text(rec.role.shortLabel)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(rec.role.badgeColor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(rec.role.badgeColor.opacity(0.12), in: Capsule())
                        Spacer()
                        Text(rec.approved ? "已通过" : "已撤销")
                            .font(.system(size: 10.5))
                            .foregroundStyle(rec.approved ? Color(nsColor: .systemGreen) : .orange)
                        Text(rec.updatedAt.formatted(.dateTime.month().day().hour().minute()))
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.leading, 22)
                }
            }
        }
    }
}

// MARK: - Right Native Inspector (Video Comments / Cover Pins + Composer)

struct ReviewInspectorColumn: View {
    @EnvironmentObject private var store: LiteReviewStore
    @ObservedObject var draft: ReviewDraftState
    var composerFocused: FocusState<Bool>.Binding

    @State private var commentInput: String = ""

    var body: some View {
        VStack(spacing: 0) {
            // Inspector Header
            HStack(spacing: 8) {
                if store.activeStageTab == .video {
                    Picker("筛选", selection: $store.showOnlyUnresolved) {
                        Text("全部 (\(store.documentState.comments.count))").tag(false)
                        Text("未解决 (\(store.documentState.unresolvedCommentCount))").tag(true)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.small)

                    Menu {
                        Button("导出 DaVinci Resolve 标记 (CSV)…") {
                            store.exportMarkers(asFCPXML: false)
                        }
                        Button("导出 FCPXML 标记 (FCPX / Premiere)…") {
                            store.exportMarkers(asFCPXML: true)
                        }
                    } label: {
                        Label("导出", systemImage: "square.and.arrow.up")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .menuStyle(.borderedButton)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(store.activeVersion == nil)
                } else {
                    Text("封面批注")
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    if let chosen = store.documentState.selectedCoverFilename {
                        Label(chosen, systemImage: "checkmark.circle.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color(nsColor: .systemGreen))
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(.bar)

            Divider()

            // List Content
            if store.activeVersion == nil {
                ContentUnavailableView("选择一条片子开始审片", systemImage: "text.bubble")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.activeStageTab == .video {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        if store.visibleComments.isEmpty {
                            Text(store.showOnlyUnresolved ? "所有修改意见都已解决" : "单击视频画面任意位置添加标点，或点「段落批注」拖选区间。")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.top, 36)
                                .padding(.horizontal, 16)
                        } else {
                            ForEach(store.visibleComments) { comment in
                                VideoCommentCard(
                                    comment: comment,
                                    player: store.player,
                                    isTimelineHovered: draft.hoveredCommentID == comment.id,
                                    onHoverChange: { hovering in
                                        draft.hoveredCommentID = hovering ? comment.id : nil
                                    },
                                    onSeek: {
                                        store.player.pause()
                                        store.player.seek(to: comment.timeSeconds, exact: true)
                                    },
                                    onToggleResolve: {
                                        store.setResolved(comment, resolved: !comment.isResolved)
                                    },
                                    onReply: { text in
                                        store.reply(to: comment, body: text)
                                    },
                                    onDelete: {
                                        store.deleteComment(comment)
                                    }
                                )
                            }
                        }
                    }
                    .padding(10)
                }
            } else {
                let activeCoverName = draft.activeCoverFilename ?? store.covers.first?.filename
                let coverPins = store.documentState.coverPins.filter { $0.coverFilename == activeCoverName }

                ScrollView {
                    LazyVStack(spacing: 8) {
                        if coverPins.isEmpty {
                            Text("点击左侧封面图任意位置即可标点提修改意见。")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .padding(.top, 36)
                        } else {
                            ForEach(coverPins) { pin in
                                CoverPinCard(
                                    pin: pin,
                                    onToggleResolve: { store.toggleCoverPinResolved(pin) },
                                    onDelete: { store.deleteCoverPin(pin) }
                                )
                            }
                        }
                    }
                    .padding(10)
                }
            }

            Divider()

            // Bottom Composer (Aligned to exact 136pt bottom deck height across all 3 columns!)
            VStack(alignment: .leading, spacing: 8) {
                if store.activeVersion != nil {
                    ComposerContextHeader(
                        player: store.player,
                        draft: draft,
                        stageTab: store.activeStageTab
                    )

                    TextField(composerPlaceholder, text: $commentInput, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .lineLimit(2...3)
                        .padding(8)
                        .frame(maxWidth: .infinity, minHeight: 54, maxHeight: 54, alignment: .topLeading)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.65), lineWidth: 0.8)
                        )
                        .focused(composerFocused)
                        .onSubmit { submitComment() }

                    HStack {
                        Text("回车发送 · ⌥滚轮 缩放 · I/O 选段")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                        Spacer()
                        Button {
                            submitComment()
                        } label: {
                            Label("发送", systemImage: "paperplane.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(commentInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } else {
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: ReviewLayoutMetrics.bottomDeckHeight, maxHeight: ReviewLayoutMetrics.bottomDeckHeight)
            .background(.bar)
        }
    }

    private var composerPlaceholder: String {
        if store.activeStageTab == .covers {
            return draft.pendingCoverPoint != nil ? "已标封面点，输入修改意见回车发送…" : "点左侧封面可标点，或直接输入意见…"
        }
        if draft.activeRange != nil {
            return "已选段落，输入修改意见回车发送…"
        }
        if draft.pendingPoint != nil {
            return "已标画面点，输入修改意见回车发送…"
        }
        return "点画面可标点，或直接输入意见回车发送…"
    }

    private func submitComment() {
        let trimmed = commentInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if store.activeStageTab == .covers {
            guard let coverName = draft.activeCoverFilename ?? store.covers.first?.filename else { return }
            let pt = draft.pendingCoverPoint ?? CGPoint(x: 0.5, y: 0.5)
            store.addCoverPin(coverFilename: coverName, point: pt, body: trimmed)
            draft.clearCoverDraft()
        } else {
            let start = draft.activeRange?.lowerBound ?? draft.pendingPointTime ?? store.player.currentTime
            let end = draft.activeRange?.upperBound
            store.addComment(body: trimmed, timeSeconds: start, endTimeSeconds: end, point: draft.pendingPoint)
            draft.clearVideoDraft()
        }
        commentInput = ""
    }
}

private struct ComposerContextHeader: View {
    @ObservedObject var player: FramePlayerController
    @ObservedObject var draft: ReviewDraftState
    let stageTab: ReviewStageTab

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 10.5))
                .foregroundStyle(Color.accentColor)
            Text(label)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            if (stageTab == .video && draft.hasVideoDraft) ||
                (stageTab == .covers && draft.pendingCoverPoint != nil) {
                Button("清除") {
                    draft.clearVideoDraft()
                    draft.clearCoverDraft()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
    }

    private var icon: String {
        if stageTab == .covers {
            return draft.pendingCoverPoint != nil ? "mappin.circle.fill" : "photo"
        }
        if draft.activeRange != nil { return "timeline.selection" }
        if draft.pendingPoint != nil { return "mappin.circle.fill" }
        return "clock"
    }

    private var label: String {
        if stageTab == .covers {
            let coverName = draft.activeCoverFilename ?? "当前封面"
            return draft.pendingCoverPoint != nil ? "封面标点 · \(coverName)" : "评论封面 · \(coverName)"
        }
        let fps = player.frameRate
        if let range = draft.activeRange {
            return "段落 \(TimecodeFormatter.format(seconds: range.lowerBound, fps: fps)) – \(TimecodeFormatter.format(seconds: range.upperBound, fps: fps))"
        }
        if draft.pendingPoint != nil {
            let t = draft.pendingPointTime ?? player.currentTime
            return "画面标点 \(TimecodeFormatter.format(seconds: t, fps: fps))"
        }
        return "当前帧 \(TimecodeFormatter.format(seconds: player.currentTime, fps: fps))"
    }
}

private struct VideoCommentCard: View {
    let comment: ReviewComment
    let player: FramePlayerController
    let isTimelineHovered: Bool
    let onHoverChange: (Bool) -> Void
    let onSeek: () -> Void
    let onToggleResolve: () -> Void
    let onReply: (String) -> Void
    let onDelete: () -> Void

    @State private var isReplying = false
    @State private var replyDraft = ""
    @State private var isCardHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("\(comment.sequenceNumber)")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(comment.isResolved ? Color(nsColor: .systemGreen) : comment.role.badgeColor, in: Circle())

                Button(action: onSeek) {
                    Text(timecodeText)
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)

                Spacer()

                Text(comment.author)
                    .font(.system(size: 10.5, weight: .medium))
                Text(comment.role.shortLabel)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(comment.role.badgeColor)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(comment.role.badgeColor.opacity(0.12), in: Capsule())
            }

            Text(comment.body)
                .font(.system(size: 12))
                .foregroundStyle(comment.isResolved ? .secondary : .primary)
                .strikethrough(comment.isResolved)
                .textSelection(.enabled)

            if !comment.replies.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(comment.replies) { reply in
                        HStack(alignment: .top, spacing: 5) {
                            Image(systemName: "arrow.turn.down.right")
                                .font(.system(size: 9))
                                .foregroundStyle(.tertiary)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(reply.author)（\(reply.role.shortLabel)）")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                Text(reply.body)
                                    .font(.system(size: 11))
                            }
                        }
                    }
                }
                .padding(.leading, 6)
                .padding(.top, 2)
            }

            HStack(spacing: 8) {
                Button(comment.isResolved ? "重新打开" : "已解决", action: onToggleResolve)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(comment.isResolved ? .secondary : Color(nsColor: .systemGreen))

                Button("回复") {
                    isReplying.toggle()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                if isCardHovered {
                    Button(role: .destructive, action: onDelete) {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("删除此批注")
                }
            }

            if isReplying {
                HStack(spacing: 5) {
                    TextField("回复此批注…", text: $replyDraft)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .onSubmit { sendReply() }
                    Button("发送") { sendReply() }
                        .controlSize(.small)
                        .disabled(replyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(10)
        .background(
            comment.isResolved ? Color(nsColor: .systemGreen).opacity(0.06) : Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay(
            CommentActiveBorderOverlay(
                comment: comment,
                player: player,
                isTimelineHovered: isTimelineHovered
            )
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            isCardHovered = hovering
            onHoverChange(hovering)
        }
        .onTapGesture(perform: onSeek)
        .contextMenu {
            Button("跳转到对应帧", action: onSeek)
            Button(comment.isResolved ? "重新打开" : "标记已解决", action: onToggleResolve)
            Divider()
            Button("删除批注", role: .destructive, action: onDelete)
        }
    }

    private var timecodeText: String {
        let fps = player.frameRate
        let start = TimecodeFormatter.format(seconds: comment.timeSeconds, fps: fps)
        if let end = comment.endTimeSeconds, comment.isRange {
            return "\(start)–\(TimecodeFormatter.format(seconds: end, fps: fps))"
        }
        return start
    }

    private func sendReply() {
        let trimmed = replyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onReply(trimmed)
        replyDraft = ""
        isReplying = false
    }
}

/// Tiny leaf overlay so playhead highlight updates ONLY the border stroke without redrawing comment content
private struct CommentActiveBorderOverlay: View {
    let comment: ReviewComment
    @ObservedObject var player: FramePlayerController
    let isTimelineHovered: Bool

    private var isPlayheadMatch: Bool {
        let t = player.currentTime
        if let end = comment.endTimeSeconds, comment.isRange {
            return t >= comment.timeSeconds - 0.02 && t <= end + 0.02
        }
        let tol = max(0.05, 1.2 / max(player.frameRate, 1))
        return abs(comment.timeSeconds - t) <= tol
    }

    var body: some View {
        let highlighted = isTimelineHovered || isPlayheadMatch
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(
                highlighted ? Color.accentColor.opacity(0.85) : Color(nsColor: .separatorColor).opacity(0.55),
                lineWidth: highlighted ? 1.5 : 0.7
            )
            .allowsHitTesting(false)
    }
}

private struct CoverPinCard: View {
    let pin: CoverAnnotationPin
    let onToggleResolve: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("\(pin.sequenceNumber)")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(pin.isResolved ? Color(nsColor: .systemGreen) : pin.role.badgeColor, in: Circle())
                Text(pin.author)
                    .font(.system(size: 11, weight: .medium))
                Text(pin.role.shortLabel)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(pin.role.badgeColor)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(pin.role.badgeColor.opacity(0.12), in: Capsule())
                Spacer()
                Button(pin.isResolved ? "重开" : "已解决", action: onToggleResolve)
                    .buttonStyle(.borderless)
                    .font(.system(size: 10.5))
                    .foregroundStyle(pin.isResolved ? .secondary : Color(nsColor: .systemGreen))
                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash").font(.system(size: 10.5))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            }
            Text(pin.body)
                .font(.system(size: 12))
                .foregroundStyle(pin.isResolved ? .secondary : .primary)
                .strikethrough(pin.isResolved)
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Onboarding, Empty State & Native Fixed-Size Sheets

private struct NASOnboardingView: View {
    @EnvironmentObject private var store: LiteReviewStore

    var body: some View {
        ContentUnavailableView {
            Label("连接公司 NAS 审片根目录", systemImage: "externaldrive.connected.to.line.below")
        } description: {
            Text("选择已挂载的公司共享盘目录（或任意本地测试文件夹）即可开始团队帧级审片、多人实时批注与封面定稿。")
        } actions: {
            Button("选择 NAS / 共享目录…") {
                store.chooseNASRoot()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
    }
}

private struct EmptyFolderReviewView: View {
    @EnvironmentObject private var store: LiteReviewStore

    var body: some View {
        ContentUnavailableView {
            Label("当前目录暂无待审成片", systemImage: "film.stack")
        } description: {
            Text("点击下方按钮上传剪好的成片到此目录，所有连接公司服务器的成员将同步看到并实时批注。")
        } actions: {
            Button("上传成片到此目录…") {
                store.showUploadSheet = true
            }
            .buttonStyle(.borderedProminent)
        }
    }
}

struct IdentitySettingsSheet: View {
    @EnvironmentObject private var store: LiteReviewStore
    @Environment(\.dismiss) private var dismiss

    @State private var nameDraft = ""
    @State private var roleDraft: ReviewRole = .editor

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("审片身份设置")
                .font(.headline)

            Form {
                TextField("我的用户名", text: $nameDraft)
                Picker("审片角色", selection: $roleDraft) {
                    ForEach(ReviewRole.allCases) { role in
                        Text(role.rawValue).tag(role)
                    }
                }
            }
            .formStyle(.grouped)

            Text("提示：多位「编辑」与「编辑负责人」均可同时参与审片并独立签核；当剪辑组负责人与编辑侧均通过时，片子自动标记为已定稿。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    store.saveIdentity(name: nameDraft, role: roleDraft)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(nameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear {
            nameDraft = store.identity.name
            roleDraft = store.identity.role
        }
    }
}

struct UploadVersionSheet: View {
    @EnvironmentObject private var store: LiteReviewStore
    @Environment(\.dismiss) private var dismiss

    @State private var sourceURL: URL?
    @State private var targetFolderURL: URL?
    @State private var appendToGroupID: String? = nil
    @State private var isDropTargeted = false

    private var allFolders: [(label: String, url: URL)] {
        guard let root = store.nasRootURL else { return [] }
        var result: [(String, URL)] = [(root.lastPathComponent, root)]
        func walk(_ nodes: [NASFolderNode], prefix: String) {
            for n in nodes {
                let pathLabel = "\(prefix) / \(n.name)"
                result.append((pathLabel, n.url))
                walk(n.subfolders, prefix: pathLabel)
            }
        }
        walk(store.folderTree, prefix: root.lastPathComponent)
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("上传成片到公司 NAS")
                .font(.headline)

            Form {
                Picker("目标项目 / 目录", selection: $targetFolderURL) {
                    ForEach(allFolders, id: \.url) { item in
                        Text(item.label).tag(Optional(item.url))
                    }
                }

                if targetFolderURL == store.selectedFolderURL && !store.videoGroups.isEmpty {
                    Picker("版本归属", selection: $appendToGroupID) {
                        Text("上传为新片子").tag(String?.none)
                        Divider()
                        ForEach(store.videoGroups) { group in
                            let nextV = (group.versions.map(\.versionNumber).max() ?? 1) + 1
                            Text("作为 \(group.displayTitle) 的新版本 (V\(nextV))").tag(Optional(group.id))
                        }
                    }
                }
            }
            .formStyle(.grouped)

            Button {
                pickVideoFile()
            } label: {
                VStack(spacing: 6) {
                    Image(systemName: sourceURL == nil ? "arrow.up.doc" : "checkmark.circle.fill")
                        .font(.system(size: 24))
                        .foregroundStyle(Color.accentColor)
                    Text(sourceURL?.lastPathComponent ?? "点击选择或直接拖入视频文件 (.mov / .mp4)")
                        .font(.system(size: 12, weight: .medium))
                }
                .frame(maxWidth: .infinity, minHeight: 82)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(
                            isDropTargeted ? Color.accentColor : Color(nsColor: .separatorColor),
                            style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                        )
                )
            }
            .buttonStyle(.plain)
            .dropDestination(for: URL.self) { urls, _ in
                guard let first = urls.first, VideoVersionParser.isVideo(first) else { return false }
                sourceURL = first
                return true
            } isTargeted: { isDropTargeted = $0 }

            if store.isUploading {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: store.uploadProgress)
                    Text("正在写入 NAS… \(Int(store.uploadProgress * 100))%")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(store.isUploading)
                Button("开始上传") {
                    guard let src = sourceURL, let folder = targetFolderURL else { return }
                    let group = store.videoGroups.first { $0.id == appendToGroupID }
                    Task {
                        let ok = await store.uploadVideo(source: src, toFolder: folder, appendToGroup: group)
                        if ok { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(sourceURL == nil || targetFolderURL == nil || store.isUploading)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            targetFolderURL = store.selectedFolderURL ?? store.nasRootURL
            appendToGroupID = store.selectedGroupID
        }
    }

    private func pickVideoFile() {
        let panel = NSOpenPanel()
        panel.title = "选择要上传的视频成片"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.movie, .mpeg4Movie, .quickTimeMovie]
        if panel.runModal() == .OK, let url = panel.url {
            sourceURL = url
        }
    }
}

struct NewNASFolderSheet: View {
    @EnvironmentObject private var store: LiteReviewStore
    @Environment(\.dismiss) private var dismiss
    let parentURL: URL?
    @State private var folderName = ""

    private var effectiveParent: URL? {
        parentURL ?? store.selectedFolderURL ?? store.nasRootURL
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("在「\(effectiveParent?.lastPathComponent ?? "根目录")」下新建目录")
                .font(.headline)

            TextField("例如：12.03 春季新品 TVC", text: $folderName)
                .textFieldStyle(.roundedBorder)
                .onSubmit { create() }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("创建") { create() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(folderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
    }

    private func create() {
        guard let parent = effectiveParent else { return }
        store.createSubfolder(named: folderName, in: parent)
        dismiss()
    }
}

enum RenameTarget: Identifiable {
    case folder(URL)
    case video(VideoVersionItem)

    var id: String {
        switch self {
        case .folder(let url): return "folder::\(url.path)"
        case .video(let ver): return "video::\(ver.id)"
        }
    }

    var title: String {
        switch self {
        case .folder: return "重命名项目文件夹"
        case .video: return "重命名视频文件"
        }
    }

    var initialName: String {
        switch self {
        case .folder(let url): return url.lastPathComponent
        case .video(let ver): return (ver.filename as NSString).deletingPathExtension
        }
    }
}

enum TrashTarget {
    case folder(URL)
    case video(VideoVersionItem)

    var alertTitle: String {
        switch self {
        case .folder(let url): return "将「\(url.lastPathComponent)」移到废纸篓？"
        case .video(let ver): return "将「\(ver.filename)」移到废纸篓？"
        }
    }

    var alertMessage: String {
        switch self {
        case .folder: return "该文件夹及其中的文件会进入系统废纸篓，可随时从废纸篓恢复。"
        case .video: return "该视频文件会进入系统废纸篓，可随时从废纸篓恢复。"
        }
    }
}

struct RenameItemSheet: View {
    @EnvironmentObject private var store: LiteReviewStore
    @Environment(\.dismiss) private var dismiss
    let target: RenameTarget
    @State private var nameDraft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(target.title)
                .font(.headline)

            TextField("输入新名称", text: $nameDraft)
                .textFieldStyle(.roundedBorder)
                .onSubmit { submit() }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("重命名") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(nameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear {
            nameDraft = target.initialName
        }
    }

    private func submit() {
        switch target {
        case .folder(let url):
            store.renameFolder(url, to: nameDraft)
        case .video(let ver):
            store.renameVideo(ver, to: nameDraft)
        }
        dismiss()
    }
}

// MARK: - Native macOS Settings (⌘,) & About Window

struct LiteAppSettingsView: View {
    @EnvironmentObject private var store: LiteReviewStore
    @State private var nameDraft = ""
    @State private var roleDraft: ReviewRole = .editor

    var body: some View {
        TabView {
            Form {
                Section("审片身份") {
                    TextField("我的用户名", text: $nameDraft)
                        .onChange(of: nameDraft) { _, newValue in
                            let clean = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !clean.isEmpty {
                                store.saveIdentity(name: clean, role: roleDraft)
                            }
                        }

                    Picker("默认角色", selection: $roleDraft) {
                        ForEach(ReviewRole.allCases) { role in
                            Text(role.rawValue).tag(role)
                        }
                    }
                    .onChange(of: roleDraft) { _, newRole in
                        store.saveIdentity(name: store.identity.name, role: newRole)
                    }
                }

                Section("公司 NAS 与实时同步") {
                    HStack {
                        Text("共享根目录")
                        Spacer()
                        Text(store.nasRootURL?.path ?? "未连接")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    HStack {
                        Button("选择 / 切换目录…") {
                            store.chooseNASRoot()
                        }
                        if let url = store.nasRootURL {
                            Button("在 Finder 中打开") {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            }
                        }
                    }

                    Picker("批注增量同步频率", selection: $store.syncIntervalSeconds) {
                        Text("极速（1.5 秒）").tag(1.5)
                        Text("标准（2 秒 · 推荐）").tag(2.0)
                        Text("省流（4 秒）").tag(4.0)
                    }
                }
            }
            .formStyle(.grouped)
            .tabItem {
                Label("通用", systemImage: "gearshape")
            }

            Form {
                Section("播放与逐帧") {
                    ShortcutRow(keys: "Space", desc: "播放 / 暂停")
                    ShortcutRow(keys: "J / K / L", desc: "倒放 / 暂停 / 倍速播放")
                    ShortcutRow(keys: "← / →", desc: "单帧后退 / 前进")
                    ShortcutRow(keys: "⇧← / ⇧→", desc: "步进 5 帧")
                    ShortcutRow(keys: "⌘ / ⇧ + 滚轮", desc: "滚轮逐帧 / 5 帧微调")
                }
                Section("时间轴与批注") {
                    ShortcutRow(keys: "⌥ + 滚轮 / = / -", desc: "放大 / 缩小时间轴（最高 60x）")
                    ShortcutRow(keys: "\\ 或 ⇧Z", desc: "一键重置为全片视图")
                    ShortcutRow(keys: "I / O", desc: "设段落起点 / 终点")
                    ShortcutRow(keys: "⌥X / Esc", desc: "清除段落选区或画面标点")
                    ShortcutRow(keys: "↑ / ↓", desc: "跳到上一条 / 下一条批注")
                    ShortcutRow(keys: "⌘U / ⌥⌘I", desc: "上传成片 / 显隐右侧批注栏")
                }
            }
            .formStyle(.grouped)
            .tabItem {
                Label("快捷键", systemImage: "keyboard")
            }
        }
        .frame(width: 480, height: 390)
        .onAppear {
            nameDraft = store.identity.name
            roleDraft = store.identity.role
        }
    }
}

private struct ShortcutRow: View {
    let keys: String
    let desc: String

    var body: some View {
        HStack {
            Text(desc)
                .font(.system(size: 12))
            Spacer()
            Text(keys)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
        }
    }
}

struct AboutDIGINFlowLiteSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 76, height: 76)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .shadow(color: .black.opacity(0.22), radius: 8, y: 3)

            VStack(spacing: 4) {
                Text("FramePin")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                Text("版本 1.0.0 · 原生 macOS 团队审片工具")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            Text("专为影视后期团队打造的极轻量局域网 NAS 审片工作台。支持精确到帧回看、画面标点与段落批注、多人无冲突实时同步、双轨会签定稿、封面方案对比以及 DaVinci / FCPXML 标记导出。")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)

            Divider()

            HStack {
                Text("Open Source · macOS Native")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("好") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 380)
    }
}
