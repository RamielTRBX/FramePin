import AVFoundation
import AppKit
import Foundation
import UniformTypeIdentifiers

// MARK: - Background NAS Actor (Zero Main-Thread Disk I/O, Zero Write Conflicts)

actor NASReviewEngine {
    static let reviewDirName = ".framepin-review"
    private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "webp", "heic", "tif", "tiff"]

    private var cachedEventsByDir: [String: [String: ReviewEventEnvelope]] = [:]

    // MARK: Directory Scanning

    func scanFolderTree(root: URL, maxDepth: Int = 2) -> [NASFolderNode] {
        scanChildren(of: root, depth: 0, maxDepth: maxDepth)
    }

    private func scanChildren(of dir: URL, depth: Int, maxDepth: Int) -> [NASFolderNode] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let dirs = urls.filter { url in
            let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            return vals?.isDirectory == true && vals?.isSymbolicLink != true && !url.lastPathComponent.hasPrefix(".")
        }
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        return dirs.map { child in
            let sub = depth < maxDepth ? scanChildren(of: child, depth: depth + 1, maxDepth: maxDepth) : []
            return NASFolderNode(name: child.lastPathComponent, url: child, subfolders: sub)
        }
    }

    func scanVideoGroups(in folder: URL) -> [VideoVersionGroup] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var grouped: [String: (title: String, items: [VideoVersionItem])] = [:]

        for url in urls where VideoVersionParser.isVideo(url) {
            let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(vals?.fileSize ?? 0)
            let modDate = vals?.contentModificationDate ?? Date.distantPast
            let parsed = VideoVersionParser.parse(filename: url.lastPathComponent)
            let key = parsed.stem.lowercased()

            let item = VideoVersionItem(
                url: url,
                filename: url.lastPathComponent,
                versionLabel: parsed.label,
                versionNumber: parsed.number,
                fileSize: size,
                modifiedAt: modDate
            )

            if var entry = grouped[key] {
                entry.items.append(item)
                grouped[key] = entry
            } else {
                grouped[key] = (parsed.stem, [item])
            }
        }

        return grouped.map { key, entry in
            let sortedVersions = entry.items.sorted { lhs, rhs in
                if lhs.versionNumber != rhs.versionNumber {
                    return lhs.versionNumber > rhs.versionNumber
                }
                return lhs.modifiedAt > rhs.modifiedAt
            }
            return VideoVersionGroup(
                stemKey: VideoVersionParser.sanitizeKey(key),
                displayTitle: entry.title,
                folderURL: folder,
                versions: sortedVersions
            )
        }
        .sorted { lhs, rhs in
            if lhs.latestVersion.modifiedAt != rhs.latestVersion.modifiedAt {
                return lhs.latestVersion.modifiedAt > rhs.latestVersion.modifiedAt
            }
            return lhs.displayTitle.localizedStandardCompare(rhs.displayTitle) == .orderedAscending
        }
    }

    // MARK: Append-Only Event Directories

    private func versionEventsDirectory(for videoURL: URL) -> URL {
        let folder = videoURL.deletingLastPathComponent()
        let key = VideoVersionParser.sanitizeKey(videoURL.lastPathComponent)
        return folder
            .appendingPathComponent(Self.reviewDirName, isDirectory: true)
            .appendingPathComponent("v_\(key)", isDirectory: true)
            .appendingPathComponent("events", isDirectory: true)
    }

    private func groupCoversDirectory(folderURL: URL, groupStemKey: String) -> URL {
        folderURL
            .appendingPathComponent(Self.reviewDirName, isDirectory: true)
            .appendingPathComponent("g_\(groupStemKey)", isDirectory: true)
            .appendingPathComponent("covers", isDirectory: true)
    }

    private func groupCoverEventsDirectory(folderURL: URL, groupStemKey: String) -> URL {
        folderURL
            .appendingPathComponent(Self.reviewDirName, isDirectory: true)
            .appendingPathComponent("g_\(groupStemKey)", isDirectory: true)
            .appendingPathComponent("events", isDirectory: true)
    }

    func appendEvent(_ payload: ReviewEventPayload, for videoURL: URL, groupStemKey: String) throws -> ReviewEventEnvelope {
        let isCoverEvent: Bool
        switch payload {
        case .addCoverPin, .setCoverPinResolved, .deleteCoverPin, .selectCover:
            isCoverEvent = true
        default:
            isCoverEvent = false
        }

        let dir = isCoverEvent
            ? groupCoverEventsDirectory(folderURL: videoURL.deletingLastPathComponent(), groupStemKey: groupStemKey)
            : versionEventsDirectory(for: videoURL)

        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let envelope = ReviewEventEnvelope(id: UUID(), timestamp: Date(), payload: payload)
        let ms = Int64(envelope.timestamp.timeIntervalSince1970 * 1000)
        let filename = "\(ms)-\(envelope.id.uuidString).json"
        let target = dir.appendingPathComponent(filename)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(envelope)
        try data.write(to: target, options: .atomic)

        var cache = cachedEventsByDir[dir.path] ?? [:]
        cache[filename] = envelope
        cachedEventsByDir[dir.path] = cache

        return envelope
    }

    /// Incremental sync: only parses brand-new event files that weren't cached yet
    func loadDocumentState(for videoURL: URL, groupStemKey: String) -> (state: ReviewDocumentState, changed: Bool) {
        let versionDir = versionEventsDirectory(for: videoURL)
        let coverDir = groupCoverEventsDirectory(folderURL: videoURL.deletingLastPathComponent(), groupStemKey: groupStemKey)

        let (vEvents, vChanged) = readIncrementalEvents(in: versionDir)
        let (cEvents, cChanged) = readIncrementalEvents(in: coverDir)

        let state = ReviewDocumentState.reduce(events: vEvents + cEvents)
        return (state, vChanged || cChanged)
    }

    private func readIncrementalEvents(in dir: URL) -> ([ReviewEventEnvelope], Bool) {
        let fm = FileManager.default
        guard let filenames = try? fm.contentsOfDirectory(atPath: dir.path) else {
            let hadCache = !(cachedEventsByDir[dir.path]?.isEmpty ?? true)
            cachedEventsByDir[dir.path] = [:]
            return ([], hadCache)
        }

        let jsonNames = Set(filenames.filter { $0.hasSuffix(".json") })
        var cache = cachedEventsByDir[dir.path] ?? [:]
        var changed = false

        // Drop deleted event files if any
        for existing in cache.keys where !jsonNames.contains(existing) {
            cache.removeValue(forKey: existing)
            changed = true
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        for name in jsonNames where cache[name] == nil {
            let fileURL = dir.appendingPathComponent(name)
            if let data = try? Data(contentsOf: fileURL),
               let event = try? decoder.decode(ReviewEventEnvelope.self, from: data) {
                cache[name] = event
                changed = true
            }
        }

        cachedEventsByDir[dir.path] = cache
        return (Array(cache.values), changed)
    }

    func loadFolderBadges(for folderURLs: [URL]) -> [String: FolderBadgeSummary] {
        var result: [String: FolderBadgeSummary] = [:]
        for folder in folderURLs {
            let groups = scanVideoGroups(in: folder)
            guard !groups.isEmpty else {
                result[folder.path] = FolderBadgeSummary()
                continue
            }
            var hasUnresolved = false
            var allApproved = true
            for group in groups {
                let (state, _) = loadDocumentState(for: group.latestVersion.url, groupStemKey: group.stemKey)
                if state.unresolvedCommentCount > 0 {
                    hasUnresolved = true
                }
                if !state.approvalSummary.isFinalApproved {
                    allApproved = false
                }
            }
            result[folder.path] = FolderBadgeSummary(
                hasUnresolved: hasUnresolved,
                isApproved: allApproved,
                videoCount: groups.count
            )
        }
        return result
    }

    // MARK: Covers Management & Frame Capture

    func listCovers(folderURL: URL, groupStemKey: String) -> [CoverVariantItem] {
        let dir = groupCoversDirectory(folderURL: folderURL, groupStemKey: groupStemKey)
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.creationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return urls.filter { Self.imageExtensions.contains($0.pathExtension.lowercased()) }
            .map { url in
                let created = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date.distantPast
                return CoverVariantItem(filename: url.lastPathComponent, url: url, createdAt: created)
            }
            .sorted { $0.createdAt < $1.createdAt }
    }

    func importCovers(urls: [URL], folderURL: URL, groupStemKey: String) throws -> [CoverVariantItem] {
        let fm = FileManager.default
        let dir = groupCoversDirectory(folderURL: folderURL, groupStemKey: groupStemKey)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        for source in urls where Self.imageExtensions.contains(source.pathExtension.lowercased()) {
            let dest = uniqueURL(in: dir, filename: source.lastPathComponent)
            try fm.copyItem(at: source, to: dest)
        }
        return listCovers(folderURL: folderURL, groupStemKey: groupStemKey)
    }

    func captureFrameCover(from videoURL: URL, at seconds: Double, folderURL: URL, groupStemKey: String) async throws -> [CoverVariantItem] {
        let dir = groupCoversDirectory(folderURL: folderURL, groupStemKey: groupStemKey)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let asset = AVURLAsset(url: videoURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero

        let cmTime = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        let (cgImage, _) = try await generator.image(at: cmTime)

        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "DIGINFlowLite", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法编码封面 PNG"])
        }

        let secLabel = String(format: "%02d-%02d", Int(seconds) / 60, Int(seconds) % 60)
        let dest = uniqueURL(in: dir, filename: "封面截帧_\(secLabel).png")
        try pngData.write(to: dest, options: .atomic)

        return listCovers(folderURL: folderURL, groupStemKey: groupStemKey)
    }

    func deleteCover(_ item: CoverVariantItem, folderURL: URL, groupStemKey: String) throws -> [CoverVariantItem] {
        try FileManager.default.removeItem(at: item.url)
        return listCovers(folderURL: folderURL, groupStemKey: groupStemKey)
    }

    // MARK: Streaming Upload to NAS

    func createFolder(named rawName: String, in parent: URL) throws -> URL {
        let clean = rawName
            .replacingOccurrences(of: "/", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            throw NSError(domain: "DIGINFlowLite", code: 2, userInfo: [NSLocalizedDescriptionKey: "文件夹名称不能为空"])
        }
        let dest = uniqueURL(in: parent, filename: clean)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: false)
        return dest
    }

    func renameFolder(_ url: URL, to rawName: String) throws -> URL {
        let clean = rawName
            .replacingOccurrences(of: "/", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            throw NSError(domain: "DIGINFlowLite", code: 4, userInfo: [NSLocalizedDescriptionKey: "名称不能为空"])
        }
        let dest = url.deletingLastPathComponent().appendingPathComponent(clean, isDirectory: true)
        guard dest != url else { return url }
        if FileManager.default.fileExists(atPath: dest.path) {
            throw NSError(domain: "DIGINFlowLite", code: 5, userInfo: [NSLocalizedDescriptionKey: "同名文件夹已存在"])
        }
        try FileManager.default.moveItem(at: url, to: dest)
        return dest
    }

    func renameVideo(_ url: URL, to rawName: String) throws -> URL {
        let cleanBase = rawName
            .replacingOccurrences(of: "/", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanBase.isEmpty else {
            throw NSError(domain: "DIGINFlowLite", code: 6, userInfo: [NSLocalizedDescriptionKey: "视频名称不能为空"])
        }
        let ext = url.pathExtension
        let finalName: String
        if !ext.isEmpty && !cleanBase.lowercased().hasSuffix(".\(ext.lowercased())") {
            finalName = "\(cleanBase).\(ext)"
        } else {
            finalName = cleanBase
        }
        let folder = url.deletingLastPathComponent()
        let dest = folder.appendingPathComponent(finalName)
        guard dest != url else { return url }
        if FileManager.default.fileExists(atPath: dest.path) {
            throw NSError(domain: "DIGINFlowLite", code: 7, userInfo: [NSLocalizedDescriptionKey: "同名视频已存在"])
        }

        let fm = FileManager.default
        let oldEventParent = versionEventsDirectory(for: url).deletingLastPathComponent()
        try fm.moveItem(at: url, to: dest)
        // Migrate sidecar event folder so existing comments & approvals follow the renamed video
        let newEventParent = versionEventsDirectory(for: dest).deletingLastPathComponent()
        if fm.fileExists(atPath: oldEventParent.path) && !fm.fileExists(atPath: newEventParent.path) {
            try? fm.moveItem(at: oldEventParent, to: newEventParent)
        }
        return dest
    }

    func trashItem(at url: URL) throws {
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    func uploadVideo(
        source: URL,
        toFolder folder: URL,
        targetFilename: String,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)

        let dest = uniqueURL(in: folder, filename: targetFilename)
        let srcHandle = try FileHandle(forReadingFrom: source)
        guard fm.createFile(atPath: dest.path, contents: nil) else {
            try? srcHandle.close()
            throw NSError(domain: "DIGINFlowLite", code: 3, userInfo: [NSLocalizedDescriptionKey: "无法在目标目录创建文件"])
        }
        let dstHandle = try FileHandle(forWritingTo: dest)
        defer {
            try? srcHandle.close()
            try? dstHandle.close()
        }

        let totalBytes = max(Int64((try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0), 1)
        var copied: Int64 = 0
        let chunkSize = 1024 * 1024 // 1MB streaming chunks

        while true {
            try Task.checkCancellation()
            let data = try srcHandle.read(upToCount: chunkSize) ?? Data()
            if data.isEmpty { break }
            try dstHandle.write(contentsOf: data)
            copied += Int64(data.count)
            progress(min(Double(copied) / Double(totalBytes), 1.0))
        }
        try dstHandle.synchronize()
        progress(1.0)
        return dest
    }

    func downloadFile(
        from source: URL,
        toDirectory directory: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        try await uploadVideo(
            source: source,
            toFolder: directory,
            targetFilename: source.lastPathComponent,
            progress: progress
        )
    }

    private func uniqueURL(in folder: URL, filename: String) -> URL {
        let fm = FileManager.default
        let base = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension
        var candidate = filename
        var idx = 2
        while fm.fileExists(atPath: folder.appendingPathComponent(candidate).path) {
            candidate = ext.isEmpty ? "\(base)_\(idx)" : "\(base)_\(idx).\(ext)"
            idx += 1
        }
        return folder.appendingPathComponent(candidate)
    }
}

// MARK: - Timeline Marker Exporter (DaVinci Resolve CSV & FCPXML)

enum MarkerExporter {
    static func daVinciResolveCSV(comments: [ReviewComment], fps: Double, clipName: String) -> String {
        var lines = ["# DaVinci Resolve Timeline Markers - \(clipName)", "Record In,Record Out,Color,Name,Notes"]
        for c in comments {
            let startTC = TimecodeFormatter.smpte(seconds: c.timeSeconds, fps: fps)
            let endTC = TimecodeFormatter.smpte(seconds: c.endTimeSeconds ?? c.timeSeconds, fps: fps)
            let color = c.isResolved ? "Green" : (c.role == .editLead ? "Blue" : "Red")
            let name = escapeCSV("#\(c.sequenceNumber) [\(c.role.shortLabel)] \(c.author)")
            let note = escapeCSV(c.body)
            lines.append("\(startTC),\(endTC),\(color),\(name),\(note)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func fcpxml(comments: [ReviewComment], fps: Double, duration: Double, clipName: String) -> String {
        let roundedFPS = max(1, Int(fps.rounded()))
        let totalFrames = max(1, Int((duration * Double(roundedFPS)).rounded()))
        var markersXML = ""
        for c in comments {
            let startFrame = max(0, Int((c.timeSeconds * Double(roundedFPS)).rounded()))
            let endFrame = c.endTimeSeconds.map { max(startFrame + 1, Int(($0 * Double(roundedFPS)).rounded())) } ?? (startFrame + 1)
            let durFrames = max(1, endFrame - startFrame)
            let value = escapeXML("#\(c.sequenceNumber) \(c.author)(\(c.role.shortLabel)): \(c.body)")
            markersXML += "                        <marker start=\"\(startFrame)/\(roundedFPS)s\" duration=\"\(durFrames)/\(roundedFPS)s\" value=\"\(value)\"/>\n"
        }
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE fcpxml>
        <fcpxml version="1.9">
            <resources>
                <format id="r1" frameDuration="1/\(roundedFPS)s" width="1920" height="1080"/>
            </resources>
            <library>
                <event name="FramePin Review Markers">
                    <project name="\(escapeXML(clipName))">
                        <sequence format="r1" duration="\(totalFrames)/\(roundedFPS)s">
                            <spine>
                                <gap name="\(escapeXML(clipName))" offset="0s" duration="\(totalFrames)/\(roundedFPS)s">
        \(markersXML)                        </gap>
                            </spine>
                        </sequence>
                    </project>
                </event>
            </library>
        </fcpxml>
        """
    }

    private static func escapeCSV(_ s: String) -> String {
        let cleaned = s.replacingOccurrences(of: "\"", with: "\"\"").replacingOccurrences(of: "\n", with: " ")
        return "\"\(cleaned)\""
    }

    private static func escapeXML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

// MARK: - Main-Actor Store

enum ReviewStageTab: String, CaseIterable, Identifiable {
    case video = "成片审片"
    case covers = "封面方案"

    var id: String { rawValue }
}

@MainActor
final class LiteReviewStore: ObservableObject {
    private static let nasRootKey = "FramePin.nasRootPath"
    private static let userNameKey = "FramePin.userName"
    private static let userRoleKey = "FramePin.userRole"
    private static let syncIntervalKey = "FramePin.syncIntervalSeconds"

    let engine = NASReviewEngine()
    let player = FramePlayerController()

    @Published var nasRootURL: URL?
    @Published var identity: ReviewerIdentity
    @Published var syncIntervalSeconds: Double {
        didSet {
            UserDefaults.standard.set(syncIntervalSeconds, forKey: Self.syncIntervalKey)
        }
    }

    @Published var folderTree: [NASFolderNode] = []
    @Published var folderBadges: [String: FolderBadgeSummary] = [:]
    @Published var selectedFolderURL: URL?
    @Published var videoGroups: [VideoVersionGroup] = []

    @Published var selectedGroupID: String?
    @Published var selectedVersionID: String?

    @Published var documentState = ReviewDocumentState()
    @Published var covers: [CoverVariantItem] = []
    @Published var activeStageTab: ReviewStageTab = .video

    @Published var showOnlyUnresolved: Bool = false
    @Published var showInspector: Bool = true
    @Published var showIdentitySheet: Bool = false
    @Published var showUploadSheet: Bool = false
    @Published var isUploading: Bool = false
    @Published var uploadProgress: Double = 0
    @Published var isDownloading: Bool = false
    @Published var downloadProgress: Double = 0
    @Published var statusBanner: String?
    @Published var errorMessage: String?

    private var syncTask: Task<Void, Never>?

    init() {
        let savedName = UserDefaults.standard.string(forKey: Self.userNameKey) ?? ""
        let savedRoleRaw = UserDefaults.standard.string(forKey: Self.userRoleKey) ?? ReviewRole.editor.rawValue
        let savedRole = ReviewRole(rawValue: savedRoleRaw) ?? .editor
        self.identity = ReviewerIdentity(name: savedName, role: savedRole)
        let savedInterval = UserDefaults.standard.double(forKey: Self.syncIntervalKey)
        self.syncIntervalSeconds = savedInterval > 0 ? savedInterval : 2.0

        if let savedPath = UserDefaults.standard.string(forKey: Self.nasRootKey),
           !savedPath.isEmpty {
            let url = URL(fileURLWithPath: savedPath, isDirectory: true)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                self.nasRootURL = url
                self.selectedFolderURL = url
            }
        }
    }

    var activeGroup: VideoVersionGroup? {
        videoGroups.first { $0.id == selectedGroupID }
    }

    var activeVersion: VideoVersionItem? {
        guard let group = activeGroup else { return nil }
        return group.versions.first { $0.id == selectedVersionID } ?? group.latestVersion
    }

    var visibleComments: [ReviewComment] {
        showOnlyUnresolved ? documentState.comments.filter { !$0.isResolved } : documentState.comments
    }

    var currentUserApproved: Bool {
        let key = "\(identity.role.rawValue)::\(identity.name)"
        return documentState.approvals[key]?.approved == true
    }

    // MARK: Identity & NAS Setup

    func saveIdentity(name: String, role: ReviewRole) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        identity = ReviewerIdentity(name: clean, role: role)
        UserDefaults.standard.set(clean, forKey: Self.userNameKey)
        UserDefaults.standard.set(role.rawValue, forKey: Self.userRoleKey)
    }

    func chooseNASRoot() {
        let panel = NSOpenPanel()
        panel.title = "选择公司 NAS / 共享审片根目录"
        panel.message = "请选择已挂载的公司共享盘目录，或先选本地文件夹体验"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            setNASRoot(url)
        }
    }

    func setNASRoot(_ url: URL) {
        nasRootURL = url
        UserDefaults.standard.set(url.path, forKey: Self.nasRootKey)
        selectedFolderURL = url
        selectedGroupID = nil
        selectedVersionID = nil
        player.load(url: nil)
        Task { await refreshAll() }
    }

    func refreshAll() async {
        guard let root = nasRootURL else { return }
        let tree = await engine.scanFolderTree(root: root, maxDepth: 2)
        folderTree = tree

        let allFolderURLs = collectFolderURLs(root: root, nodes: tree)
        let fBadges = await engine.loadFolderBadges(for: allFolderURLs)
        if folderBadges != fBadges {
            folderBadges = fBadges
        }

        let targetFolder: URL
        if let current = selectedFolderURL, FileManager.default.fileExists(atPath: current.path) {
            targetFolder = current
        } else {
            targetFolder = tree.first?.url ?? root
        }
        selectedFolderURL = targetFolder
        await loadFolder(targetFolder)
    }

    private func collectFolderURLs(root: URL, nodes: [NASFolderNode]) -> [URL] {
        var urls: [URL] = [root]
        func walk(_ list: [NASFolderNode]) {
            for n in list {
                urls.append(n.url)
                walk(n.subfolders)
            }
        }
        walk(nodes)
        return urls
    }

    func loadFolder(_ folderURL: URL) async {
        selectedFolderURL = folderURL
        let groups = await engine.scanVideoGroups(in: folderURL)
        videoGroups = groups

        let folderBadge = await engine.loadFolderBadges(for: [folderURL])
        if let updated = folderBadge[folderURL.path], folderBadges[folderURL.path] != updated {
            folderBadges[folderURL.path] = updated
        }

        if let currentID = selectedGroupID, groups.contains(where: { $0.id == currentID }) {
            if let group = activeGroup, let ver = activeVersion {
                await activateVersion(ver, in: group, preserveTime: true)
            }
        } else if let first = groups.first {
            await selectGroup(first)
        } else {
            selectedGroupID = nil
            selectedVersionID = nil
            documentState = ReviewDocumentState()
            covers = []
            player.load(url: nil)
            stopRealtimeSync()
        }
    }

    func selectGroup(_ group: VideoVersionGroup) async {
        selectedGroupID = group.id
        await activateVersion(group.latestVersion, in: group, preserveTime: false)
    }

    func switchVersion(_ version: VideoVersionItem) async {
        guard let group = activeGroup else { return }
        let keepTime = player.currentTime
        await activateVersion(version, in: group, preserveTime: true, overrideStartTime: keepTime)
    }

    private func activateVersion(
        _ version: VideoVersionItem,
        in group: VideoVersionGroup,
        preserveTime: Bool,
        overrideStartTime: Double? = nil
    ) async {
        let sameURL = (player.currentURL == version.url)
        selectedVersionID = version.id

        if !sameURL {
            player.load(url: version.url, startAt: preserveTime ? overrideStartTime : nil)
        }

        let (state, _) = await engine.loadDocumentState(for: version.url, groupStemKey: group.stemKey)
        documentState = state
        covers = await engine.listCovers(folderURL: group.folderURL, groupStemKey: group.stemKey)
        await refreshFolderBadge(for: group.folderURL)

        startRealtimeSync(for: version.url, group: group)
    }

    // MARK: Lightweight Incremental Sync (2s interval, 0 reads when unchanged)

    private func startRealtimeSync(for videoURL: URL, group: VideoVersionGroup) {
        syncTask?.cancel()
        syncTask = Task { [weak self] in
            while !Task.isCancelled {
                let interval = max(1.0, self?.syncIntervalSeconds ?? 2.0)
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled, let self else { break }
                let (state, changed) = await self.engine.loadDocumentState(for: videoURL, groupStemKey: group.stemKey)
                let latestCovers = await self.engine.listCovers(folderURL: group.folderURL, groupStemKey: group.stemKey)
                if changed || state != self.documentState {
                    self.documentState = state
                    await self.refreshFolderBadge(for: group.folderURL)
                }
                if latestCovers != self.covers {
                    self.covers = latestCovers
                }
            }
        }
    }

    private func stopRealtimeSync() {
        syncTask?.cancel()
        syncTask = nil
    }

    private func refreshFolderBadge(for folderURL: URL) async {
        let map = await engine.loadFolderBadges(for: [folderURL])
        if let next = map[folderURL.path], folderBadges[folderURL.path] != next {
            folderBadges[folderURL.path] = next
        }
    }

    // MARK: Comment, Approval & Cover Mutations (Off-Thread Append-Only Writes)

    func addComment(body: String, timeSeconds: Double, endTimeSeconds: Double?, point: CGPoint?) {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let version = activeVersion, let group = activeGroup else { return }

        let comment = ReviewComment(
            id: UUID(),
            sequenceNumber: 0,
            timeSeconds: TimecodeFormatter.snap(timeSeconds, fps: player.frameRate),
            endTimeSeconds: endTimeSeconds.map { TimecodeFormatter.snap($0, fps: player.frameRate) },
            annotationX: point.map { Double($0.x) },
            annotationY: point.map { Double($0.y) },
            body: trimmed,
            author: identity.name,
            role: identity.role,
            createdAt: Date(),
            isResolved: false,
            replies: []
        )
        postEvent(.addComment(comment), version: version, group: group)
    }

    func reply(to comment: ReviewComment, body: String) {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let version = activeVersion, let group = activeGroup else { return }
        let reply = ReviewReply(
            id: UUID(),
            author: identity.name,
            role: identity.role,
            body: trimmed,
            createdAt: Date()
        )
        postEvent(.addReply(commentID: comment.id, reply: reply), version: version, group: group)
    }

    func setResolved(_ comment: ReviewComment, resolved: Bool) {
        guard let version = activeVersion, let group = activeGroup else { return }
        postEvent(.setResolved(commentID: comment.id, resolved: resolved), version: version, group: group)
    }

    func deleteComment(_ comment: ReviewComment) {
        guard let version = activeVersion, let group = activeGroup else { return }
        postEvent(.deleteComment(commentID: comment.id), version: version, group: group)
    }

    func toggleCurrentUserApproval() {
        guard identity.role.canSignOff, let version = activeVersion, let group = activeGroup else { return }
        let next = !currentUserApproved
        postEvent(.setApproval(reviewerName: identity.name, role: identity.role, approved: next), version: version, group: group)
    }

    func addCoverPin(coverFilename: String, point: CGPoint, body: String) {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let version = activeVersion, let group = activeGroup else { return }
        let pin = CoverAnnotationPin(
            id: UUID(),
            sequenceNumber: 0,
            coverFilename: coverFilename,
            x: Double(point.x),
            y: Double(point.y),
            body: trimmed,
            author: identity.name,
            role: identity.role,
            createdAt: Date(),
            isResolved: false
        )
        postEvent(.addCoverPin(pin), version: version, group: group)
    }

    func toggleCoverPinResolved(_ pin: CoverAnnotationPin) {
        guard let version = activeVersion, let group = activeGroup else { return }
        postEvent(.setCoverPinResolved(pinID: pin.id, resolved: !pin.isResolved), version: version, group: group)
    }

    func deleteCoverPin(_ pin: CoverAnnotationPin) {
        guard let version = activeVersion, let group = activeGroup else { return }
        postEvent(.deleteCoverPin(pinID: pin.id), version: version, group: group)
    }

    func selectFinalCover(_ filename: String?) {
        guard let version = activeVersion, let group = activeGroup else { return }
        postEvent(.selectCover(filename: filename, reviewerName: identity.name, role: identity.role), version: version, group: group)
    }

    func importCoverFiles(_ urls: [URL]) {
        guard let group = activeGroup else { return }
        Task {
            do {
                let updated = try await engine.importCovers(urls: urls, folderURL: group.folderURL, groupStemKey: group.stemKey)
                covers = updated
                flashStatus("已导入 \(urls.count) 张封面方案")
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func captureCurrentFrameAsCover() {
        guard let version = activeVersion, let group = activeGroup else { return }
        let time = player.currentTime
        Task {
            do {
                let updated = try await engine.captureFrameCover(
                    from: version.url,
                    at: time,
                    folderURL: group.folderURL,
                    groupStemKey: group.stemKey
                )
                covers = updated
                flashStatus("已截取当前帧 (\(TimecodeFormatter.format(seconds: time, fps: player.frameRate))) 存入封面方案")
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func deleteCover(_ item: CoverVariantItem) {
        guard let group = activeGroup else { return }
        Task {
            do {
                let updated = try await engine.deleteCover(item, folderURL: group.folderURL, groupStemKey: group.stemKey)
                covers = updated
                if documentState.selectedCoverFilename == item.filename {
                    selectFinalCover(nil)
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func postEvent(_ payload: ReviewEventPayload, version: VideoVersionItem, group: VideoVersionGroup) {
        Task {
            do {
                _ = try await engine.appendEvent(payload, for: version.url, groupStemKey: group.stemKey)
                let (state, _) = await engine.loadDocumentState(for: version.url, groupStemKey: group.stemKey)
                documentState = state
                await refreshFolderBadge(for: group.folderURL)
            } catch {
                errorMessage = "写入 NAS 审片记录失败：\(error.localizedDescription)"
            }
        }
    }

    // MARK: Upload & Folder Creation

    func createSubfolder(named name: String, in parent: URL) {
        Task {
            do {
                let created = try await engine.createFolder(named: name, in: parent)
                await refreshAll()
                await loadFolder(created)
                flashStatus("已创建目录：\(created.lastPathComponent)")
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func renameFolder(_ folderURL: URL, to newName: String) {
        Task {
            do {
                let renamed = try await engine.renameFolder(folderURL, to: newName)
                if selectedFolderURL == folderURL {
                    selectedFolderURL = renamed
                }
                await refreshAll()
                flashStatus("已重命名为：\(renamed.lastPathComponent)")
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func trashFolder(_ folderURL: URL) {
        guard folderURL != nasRootURL else { return }
        Task {
            do {
                if selectedFolderURL?.path.hasPrefix(folderURL.path) == true {
                    player.load(url: nil)
                    selectedFolderURL = folderURL.deletingLastPathComponent()
                }
                try await engine.trashItem(at: folderURL)
                await refreshAll()
                flashStatus("已将目录移到废纸篓")
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func renameVideo(_ version: VideoVersionItem, to newName: String) {
        let folder = version.url.deletingLastPathComponent()
        Task {
            do {
                player.pause()
                let renamed = try await engine.renameVideo(version.url, to: newName)
                await loadFolder(folder)
                if let group = videoGroups.first(where: { g in g.versions.contains(where: { $0.url == renamed }) }),
                   let newVer = group.versions.first(where: { $0.url == renamed }) {
                    selectedGroupID = group.id
                    await activateVersion(newVer, in: group, preserveTime: false)
                }
                flashStatus("视频已重命名为：\(renamed.lastPathComponent)")
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func trashVideo(_ version: VideoVersionItem) {
        let folder = version.url.deletingLastPathComponent()
        Task {
            do {
                player.load(url: nil)
                try await engine.trashItem(at: version.url)
                selectedVersionID = nil
                await refreshAll()
                await loadFolder(folder)
                flashStatus("已将视频移到废纸篓")
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func uploadVideo(source: URL, toFolder folder: URL, appendToGroup: VideoVersionGroup?) async -> Bool {
        isUploading = true
        uploadProgress = 0
        defer {
            isUploading = false
            uploadProgress = 0
        }

        let ext = source.pathExtension.isEmpty ? "mov" : source.pathExtension
        let parsedSource = VideoVersionParser.parse(filename: source.lastPathComponent)
        let targetName: String
        if let group = appendToGroup {
            // If user already named their file with a version number (e.g. xxx-xxxv2.mov), preserve their version number instead of duplicating!
            if parsedSource.label != nil && parsedSource.stem.lowercased() == group.displayTitle.lowercased() {
                targetName = source.lastPathComponent
            } else {
                let nextVer = max(1, (group.versions.map(\.versionNumber).max() ?? 1)) + 1
                targetName = "\(group.displayTitle)_V\(nextVer).\(ext)"
            }
        } else {
            targetName = source.lastPathComponent
        }

        do {
            let uploadedURL = try await engine.uploadVideo(
                source: source,
                toFolder: folder,
                targetFilename: targetName,
                progress: { [weak self] p in
                    Task { @MainActor [weak self] in
                        self?.uploadProgress = p
                    }
                }
            )
            await loadFolder(folder)
            if let matchingGroup = videoGroups.first(where: { g in g.versions.contains(where: { $0.url == uploadedURL }) }),
               let ver = matchingGroup.versions.first(where: { $0.url == uploadedURL }) {
                selectedGroupID = matchingGroup.id
                await activateVersion(ver, in: matchingGroup, preserveTime: false)
            }
            flashStatus("上传完成：\(uploadedURL.lastPathComponent)")
            return true
        } catch {
            errorMessage = "上传失败：\(error.localizedDescription)"
            return false
        }
    }

    // MARK: Download Video & Covers to User-Selected Local Folder

    func downloadActiveVideoToLocal() {
        guard let version = activeVersion else { return }
        downloadFilesToLocal([version.url], title: "选择视频下载保存目录")
    }

    func downloadCoversToLocal(_ items: [CoverVariantItem]) {
        guard !items.isEmpty else { return }
        downloadFilesToLocal(items.map(\.url), title: items.count == 1 ? "选择封面保存目录" : "选择全部封面保存目录")
    }

    private func downloadFilesToLocal(_ urls: [URL], title: String) {
        guard !urls.isEmpty, !isDownloading else { return }
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = "下载到此目录"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let targetDir = panel.url else { return }

        isDownloading = true
        downloadProgress = 0
        Task {
            defer {
                isDownloading = false
                downloadProgress = 0
            }
            do {
                let totalCount = urls.count
                var savedURLs: [URL] = []
                for (index, source) in urls.enumerated() {
                    let saved = try await engine.downloadFile(from: source, toDirectory: targetDir) { [weak self] fileProgress in
                        let overall = (Double(index) + fileProgress) / Double(totalCount)
                        Task { @MainActor [weak self] in
                            self?.downloadProgress = overall
                        }
                    }
                    savedURLs.append(saved)
                }
                if savedURLs.count == 1, let first = savedURLs.first {
                    flashStatus("已下载：\(first.lastPathComponent) → \(targetDir.lastPathComponent)")
                } else {
                    flashStatus("已下载 \(savedURLs.count) 个文件 → \(targetDir.lastPathComponent)")
                }
            } catch {
                errorMessage = "下载失败：\(error.localizedDescription)"
            }
        }
    }

    // MARK: Export Timeline Markers

    func exportMarkers(asFCPXML: Bool) {
        guard let version = activeVersion else { return }
        let targetComments = visibleComments
        guard !targetComments.isEmpty else {
            flashStatus("当前没有可导出的批注")
            return
        }

        let panel = NSSavePanel()
        panel.title = asFCPXML ? "导出 FCPXML 时间线标记" : "导出 DaVinci Resolve 标记 CSV"
        let stem = (version.filename as NSString).deletingPathExtension
        panel.nameFieldStringValue = asFCPXML ? "\(stem)_Markers.fcpxml" : "\(stem)_Markers.csv"
        panel.allowedContentTypes = [asFCPXML ? .xml : .commaSeparatedText]

        if panel.runModal() == .OK, let dest = panel.url {
            let content = asFCPXML
                ? MarkerExporter.fcpxml(comments: targetComments, fps: player.frameRate, duration: player.duration, clipName: stem)
                : MarkerExporter.daVinciResolveCSV(comments: targetComments, fps: player.frameRate, clipName: stem)
            do {
                try content.write(to: dest, atomically: true, encoding: .utf8)
                flashStatus("已导出 \(targetComments.count) 条时间线标记")
            } catch {
                errorMessage = "导出失败：\(error.localizedDescription)"
            }
        }
    }

    func flashStatus(_ text: String) {
        statusBanner = text
        Task {
            try? await Task.sleep(for: .seconds(3.0))
            if statusBanner == text {
                statusBanner = nil
            }
        }
    }
}
