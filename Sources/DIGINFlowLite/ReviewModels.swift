import Foundation
import SwiftUI

// MARK: - Reviewer Identity & Multi-Editor Approval

enum ReviewRole: String, Codable, CaseIterable, Identifiable, Sendable {
    case editor = "剪辑师"
    case editLead = "剪辑组负责人"
    case writer = "编辑"
    case editorialLead = "编辑负责人"

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .editor: return "剪辑"
        case .editLead: return "剪辑负责人"
        case .writer: return "编辑"
        case .editorialLead: return "编辑负责人"
        }
    }

    var badgeColor: Color {
        switch self {
        case .editor: return Color(nsColor: .systemBlue)
        case .editLead: return Color(nsColor: .systemIndigo)
        case .writer: return Color(nsColor: .systemTeal)
        case .editorialLead: return Color(nsColor: .systemPurple)
        }
    }

    /// 是否有权参与「定稿会签」（剪辑组负责人 / 编辑 / 编辑负责人）
    var canSignOff: Bool {
        self != .editor
    }

    /// 归属编辑侧（多位编辑 + 编辑负责人）
    var isEditorialTrack: Bool {
        self == .writer || self == .editorialLead
    }
}

struct ReviewerIdentity: Codable, Equatable, Sendable {
    var name: String
    var role: ReviewRole
}

struct ReviewerApprovalRecord: Codable, Equatable, Identifiable, Sendable {
    var id: String { "\(role.rawValue)::\(reviewerName)" }
    let reviewerName: String
    let role: ReviewRole
    var approved: Bool
    var updatedAt: Date
}

struct ApprovalSummary: Equatable, Sendable {
    let editLeadRecords: [ReviewerApprovalRecord]
    let editorialRecords: [ReviewerApprovalRecord]

    var isEditLeadApproved: Bool {
        editLeadRecords.contains(where: \.approved)
    }

    var approvedEditorialNames: [String] {
        editorialRecords.filter(\.approved).map { rec in
            rec.role == .editorialLead ? "\(rec.reviewerName)(负责人)" : rec.reviewerName
        }
    }

    var approvedEditLeadNames: [String] {
        editLeadRecords.filter(\.approved).map(\.reviewerName)
    }

    /// 编辑侧是否通过：至少有一位编辑或编辑负责人通过，且编辑负责人未处于显式撤销后的未通过覆盖状态
    var isEditorialApproved: Bool {
        let hasAnyApproved = editorialRecords.contains(where: \.approved)
        guard hasAnyApproved else { return false }
        // 如果编辑负责人参与并明确取消了通过，则仍视为未通过
        let leadRecords = editorialRecords.filter { $0.role == .editorialLead }
        if !leadRecords.isEmpty && !leadRecords.contains(where: \.approved) {
            return false
        }
        return true
    }

    /// 最终定稿：剪辑组负责人 与 编辑侧 同时通过
    var isFinalApproved: Bool {
        isEditLeadApproved && isEditorialApproved
    }
}

// MARK: - Video Comments, Frame Pins, Ranges & Covers

struct ReviewReply: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let author: String
    let role: ReviewRole
    let body: String
    let createdAt: Date
}

struct ReviewComment: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var sequenceNumber: Int
    let timeSeconds: Double
    let endTimeSeconds: Double?
    let annotationX: Double?
    let annotationY: Double?
    let body: String
    let author: String
    let role: ReviewRole
    let createdAt: Date
    var isResolved: Bool
    var replies: [ReviewReply]

    var isRange: Bool {
        if let end = endTimeSeconds { return end > timeSeconds + 0.01 }
        return false
    }

    var hasCanvasPin: Bool {
        annotationX != nil && annotationY != nil
    }
}

struct CoverAnnotationPin: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var sequenceNumber: Int
    let coverFilename: String
    let x: Double
    let y: Double
    let body: String
    let author: String
    let role: ReviewRole
    let createdAt: Date
    var isResolved: Bool
}

struct CoverVariantItem: Identifiable, Equatable, Hashable, Sendable {
    var id: String { filename }
    let filename: String
    let url: URL
    let createdAt: Date
}

// MARK: - Append-Only NAS Event Log (Zero Concurrent Write Conflicts)

enum ReviewEventPayload: Codable, Sendable {
    case addComment(ReviewComment)
    case addReply(commentID: UUID, reply: ReviewReply)
    case setResolved(commentID: UUID, resolved: Bool)
    case deleteComment(commentID: UUID)
    case setApproval(reviewerName: String, role: ReviewRole, approved: Bool)
    case addCoverPin(CoverAnnotationPin)
    case setCoverPinResolved(pinID: UUID, resolved: Bool)
    case deleteCoverPin(pinID: UUID)
    case selectCover(filename: String?, reviewerName: String, role: ReviewRole)
}

struct ReviewEventEnvelope: Codable, Identifiable, Sendable {
    let id: UUID
    let timestamp: Date
    let payload: ReviewEventPayload
}

struct ReviewDocumentState: Equatable, Sendable {
    var comments: [ReviewComment] = []
    var approvals: [String: ReviewerApprovalRecord] = [:]
    var coverPins: [CoverAnnotationPin] = []
    var selectedCoverFilename: String? = nil
    var selectedCoverBy: String? = nil

    var approvalSummary: ApprovalSummary {
        let all = Array(approvals.values).sorted { $0.updatedAt > $1.updatedAt }
        return ApprovalSummary(
            editLeadRecords: all.filter { $0.role == .editLead },
            editorialRecords: all.filter { $0.role.isEditorialTrack }
        )
    }

    var unresolvedCommentCount: Int {
        comments.filter { !$0.isResolved }.count
    }

    static func reduce(events: [ReviewEventEnvelope]) -> ReviewDocumentState {
        let sorted = events.sorted {
            if $0.timestamp != $1.timestamp { return $0.timestamp < $1.timestamp }
            return $0.id.uuidString < $1.id.uuidString
        }

        var state = ReviewDocumentState()
        var nextCommentSeq = 1
        var nextCoverPinSeq = 1

        for event in sorted {
            switch event.payload {
            case .addComment(var comment):
                if !state.comments.contains(where: { $0.id == comment.id }) {
                    comment.sequenceNumber = nextCommentSeq
                    nextCommentSeq += 1
                    state.comments.append(comment)
                }
            case .addReply(let commentID, let reply):
                if let idx = state.comments.firstIndex(where: { $0.id == commentID }),
                   !state.comments[idx].replies.contains(where: { $0.id == reply.id }) {
                    state.comments[idx].replies.append(reply)
                }
            case .setResolved(let commentID, let resolved):
                if let idx = state.comments.firstIndex(where: { $0.id == commentID }) {
                    state.comments[idx].isResolved = resolved
                }
            case .deleteComment(let commentID):
                state.comments.removeAll { $0.id == commentID }
            case .setApproval(let name, let role, let approved):
                let key = "\(role.rawValue)::\(name)"
                state.approvals[key] = ReviewerApprovalRecord(
                    reviewerName: name,
                    role: role,
                    approved: approved,
                    updatedAt: event.timestamp
                )
            case .addCoverPin(var pin):
                if !state.coverPins.contains(where: { $0.id == pin.id }) {
                    pin.sequenceNumber = nextCoverPinSeq
                    nextCoverPinSeq += 1
                    state.coverPins.append(pin)
                }
            case .setCoverPinResolved(let pinID, let resolved):
                if let idx = state.coverPins.firstIndex(where: { $0.id == pinID }) {
                    state.coverPins[idx].isResolved = resolved
                }
            case .deleteCoverPin(let pinID):
                state.coverPins.removeAll { $0.id == pinID }
            case .selectCover(let filename, let reviewerName, _):
                state.selectedCoverFilename = filename
                state.selectedCoverBy = filename == nil ? nil : reviewerName
            }
        }

        // Compact sequential numbering (1, 2, 3...) for surviving comments & cover pins so deleted gaps never linger
        for idx in state.comments.indices {
            state.comments[idx].sequenceNumber = idx + 1
        }
        for idx in state.coverPins.indices {
            state.coverPins[idx].sequenceNumber = idx + 1
        }

        return state
    }
}

// MARK: - NAS Directory & Version Stack Models

struct NASFolderNode: Identifiable, Hashable, Sendable {
    var id: String { url.path }
    let name: String
    let url: URL
    let subfolders: [NASFolderNode]
}

struct VideoVersionItem: Identifiable, Hashable, Sendable {
    var id: String { url.path }
    let url: URL
    let filename: String
    let versionLabel: String?
    let versionNumber: Int
    let fileSize: Int64
    let modifiedAt: Date

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }
}

struct VideoVersionGroup: Identifiable, Hashable, Sendable {
    var id: String { "\(folderURL.path)::\(stemKey)" }
    let stemKey: String
    let displayTitle: String
    let folderURL: URL
    let versions: [VideoVersionItem] // Sorted newest first (V3, V2, V1)

    var latestVersion: VideoVersionItem {
        versions[0]
    }
}

struct FolderBadgeSummary: Equatable, Sendable {
    var hasUnresolved: Bool = false
    var isApproved: Bool = false
    var videoCount: Int = 0
}

// MARK: - Timecode & Version Parsing Utilities

enum TimecodeFormatter {
    static func format(seconds: Double, fps: Double) -> String {
        let safeFPS = max(fps, 1)
        let roundedFPS = max(1, Int(safeFPS.rounded()))
        let totalFrames = max(0, Int((seconds * safeFPS).rounded()))
        let totalSecs = totalFrames / roundedFPS
        let frames = totalFrames % roundedFPS
        let hours = totalSecs / 3600
        let mins = (totalSecs % 3600) / 60
        let secs = totalSecs % 60
        if hours > 0 {
            return String(format: "%02d:%02d:%02d:%02d", hours, mins, secs, frames)
        }
        return String(format: "%02d:%02d:%02d", mins, secs, frames)
    }

    static func smpte(seconds: Double, fps: Double) -> String {
        let safeFPS = max(fps, 1)
        let roundedFPS = max(1, Int(safeFPS.rounded()))
        let totalFrames = max(0, Int((seconds * safeFPS).rounded()))
        let totalSecs = totalFrames / roundedFPS
        let frames = totalFrames % roundedFPS
        let hours = totalSecs / 3600
        let mins = (totalSecs % 3600) / 60
        let secs = totalSecs % 60
        return String(format: "%02d:%02d:%02d:%02d", hours, mins, secs, frames)
    }

    static func snap(_ seconds: Double, fps: Double) -> Double {
        let safeFPS = max(fps, 1)
        return (max(0, seconds) * safeFPS).rounded() / safeFPS
    }
}

enum VideoVersionParser {
    static let videoExtensions: Set<String> = [
        "mov", "mp4", "m4v", "mxf", "mkv", "avi", "mts", "m2ts"
    ]

    static func isVideo(_ url: URL) -> Bool {
        videoExtensions.contains(url.pathExtension.lowercased())
    }

    /// Parses "xxx-xxxv1.mov", "春季TVC_V2.mov", "片名 v3 final.mp4" -> (stem, label, number)
    /// Files without an explicit vN suffix return label = nil so we never display a redundant fake "V1" tag.
    static func parse(filename: String) -> (stem: String, label: String?, number: Int) {
        let base = (filename as NSString).deletingPathExtension
        // Match separated or directly attached trailing vN (e.g. "xxx-xxxv1", "xxx_V2", "xxx v3_final")
        let pattern = #"^(.*?)[\s._-]*[vV](\d{1,3})(?:[\s._-]+(?:final|cut|edit|fix|master|rev\d*))?$"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
           let match = regex.firstMatch(in: base, range: NSRange(base.startIndex..., in: base)),
           let stemRange = Range(match.range(at: 1), in: base),
           let numRange = Range(match.range(at: 2), in: base),
           let num = Int(base[numRange]) {
            let cleanStem = String(base[stemRange])
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "._-")))
            if !cleanStem.isEmpty {
                return (cleanStem, "V\(num)", num)
            }
        }
        return (base, nil, 0)
    }

    static func sanitizeKey(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let mapped = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let str = String(mapped).trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        return str.isEmpty ? "clip" : String(str.prefix(80))
    }
}
