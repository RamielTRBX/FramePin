import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Shared Layout Metrics (Exact 3-Column Bottom Alignment)

enum ReviewLayoutMetrics {
    static let bottomDeckHeight: CGFloat = 136
}

// MARK: - Unified Draft State Shared Between Stage & Inspector

@MainActor
final class ReviewDraftState: ObservableObject {
    @Published var pendingPoint: CGPoint?
    @Published var pendingPointTime: Double?

    /// Single source of truth for range selection (replaces two-step rangeIn/pendingRange!)
    @Published var activeRange: ClosedRange<Double>?

    @Published var hoveredCommentID: UUID?
    @Published var activeCoverFilename: String?
    @Published var pendingCoverPoint: CGPoint?

    var hasVideoDraft: Bool {
        pendingPoint != nil || activeRange != nil
    }

    func activateRange(around currentTime: Double, duration: Double, fps: Double) {
        let dur = max(duration, 0.2)
        let start = TimecodeFormatter.snap(min(max(0, currentTime), dur), fps: fps)
        let defaultSpan = min(max(dur * 0.10, 2.0), 6.0)
        var end = TimecodeFormatter.snap(min(dur, start + defaultSpan), fps: fps)
        if end <= start + (1.0 / max(fps, 1)) {
            let backStart = TimecodeFormatter.snap(max(0, start - defaultSpan), fps: fps)
            end = start
            activeRange = backStart...max(backStart + 0.1, end)
        } else {
            activeRange = start...end
        }
        pendingPoint = nil
        pendingPointTime = nil
    }

    func setRangeIn(_ time: Double, duration: Double, fps: Double) {
        let snapped = TimecodeFormatter.snap(min(max(0, time), max(duration, 0.2)), fps: fps)
        if let existing = activeRange, snapped < existing.upperBound - (1.0 / max(fps, 1)) {
            activeRange = snapped...existing.upperBound
        } else {
            activateRange(around: snapped, duration: duration, fps: fps)
        }
    }

    func setRangeOut(_ time: Double, duration: Double, fps: Double) {
        let snapped = TimecodeFormatter.snap(min(max(0, time), max(duration, 0.2)), fps: fps)
        if let existing = activeRange {
            if snapped > existing.lowerBound + (1.0 / max(fps, 1)) {
                activeRange = existing.lowerBound...snapped
            } else if snapped < existing.lowerBound - (1.0 / max(fps, 1)) {
                activeRange = snapped...existing.lowerBound
            }
        } else {
            let start = TimecodeFormatter.snap(max(0, snapped - min(max(duration * 0.10, 2.0), 6.0)), fps: fps)
            activeRange = start...max(start + 0.1, snapped)
        }
        pendingPoint = nil
        pendingPointTime = nil
    }

    func clearVideoDraft() {
        pendingPoint = nil
        pendingPointTime = nil
        activeRange = nil
    }

    func clearCoverDraft() {
        pendingCoverPoint = nil
    }
}

// MARK: - 1. Video Review Stage (Frame-Accurate Canvas + NLE Dual-Track Timeline)

struct VideoReviewStageView: View {
    @EnvironmentObject private var store: LiteReviewStore
    @ObservedObject var player: FramePlayerController
    @ObservedObject var draft: ReviewDraftState
    let onFocusComposer: () -> Void

    @State private var zoomScale: Double = 1.0
    @State private var viewportStart: Double = 0.0

    var body: some View {
        VStack(spacing: 0) {
            // Video Canvas Area
            ZStack {
                Color.black

                LitePlayerLayerSurface(player: player.player) { rect in
                    player.actualVideoRect = rect
                }

                VideoCanvasAnnotationLayer(
                    player: player,
                    comments: store.visibleComments,
                    draft: draft,
                    nextNumber: store.documentState.comments.count + 1,
                    onPlacePin: { point, time in
                        player.pause()
                        draft.activeRange = nil
                        draft.pendingPoint = point
                        draft.pendingPointTime = TimecodeFormatter.snap(time, fps: player.frameRate)
                        onFocusComposer()
                    },
                    onSeekComment: { comment in
                        player.pause()
                        player.seek(to: comment.timeSeconds, exact: true)
                    }
                )

                if player.isLoadingVideo {
                    ProgressView()
                        .controlSize(.regular)
                        .padding(14)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            // Viewport-Virtualized NLE Timeline + Minimap Navigator + Self-Explanatory Transport
            NLETimelineTransportBar(
                player: player,
                comments: store.visibleComments,
                draft: draft,
                zoomScale: $zoomScale,
                viewportStart: $viewportStart,
                onApplyZoom: { newScale in
                    applyZoom(newScale, anchorTime: player.currentTime)
                },
                onCaptureCover: { store.captureCurrentFrameAsCover() },
                onFocusComposer: onFocusComposer
            )
        }
        .background(
            TimelineWheelMonitor(
                onOptionZoom: { factor in
                    applyZoom(zoomScale * factor, anchorTime: player.currentTime)
                },
                onWheelStepFrames: { delta in
                    player.stepFrames(delta)
                }
            )
        )
        .background(
            ReviewKeyboardMonitor(
                onSpace: { player.togglePlayback() },
                onStepFrame: { delta in player.stepFrames(delta) },
                onShuttleBackward: { player.shuttleBackward() },
                onPause: { player.pause() },
                onShuttleForward: { player.shuttleForward() },
                onSetRangeIn: {
                    player.pause()
                    draft.setRangeIn(player.currentTime, duration: player.duration, fps: player.frameRate)
                    onFocusComposer()
                },
                onSetRangeOut: {
                    player.pause()
                    draft.setRangeOut(player.currentTime, duration: player.duration, fps: player.frameRate)
                    onFocusComposer()
                },
                onClearRange: {
                    draft.activeRange = nil
                },
                onZoomIn: {
                    applyZoom(zoomScale * 1.5, anchorTime: player.currentTime)
                },
                onZoomOut: {
                    applyZoom(zoomScale / 1.5, anchorTime: player.currentTime)
                },
                onZoomFit: {
                    applyZoom(1.0, anchorTime: player.currentTime)
                },
                onJumpMarker: { direction in
                    jumpMarker(direction: direction)
                },
                onEscape: {
                    if draft.hasVideoDraft {
                        draft.clearVideoDraft()
                        return true
                    }
                    return false
                }
            )
        )
        .onChange(of: player.currentURL) { _, _ in
            zoomScale = 1.0
            viewportStart = 0.0
        }
        .onChange(of: player.currentFrame) { _, _ in
            keepTimeInViewport(player.currentTime)
        }
    }

    private func applyZoom(_ rawScale: Double, anchorTime: Double) {
        let clampedScale = min(60.0, max(1.0, rawScale))
        let dur = max(player.duration, 0.01)
        let oldVisible = dur / max(zoomScale, 1.0)
        let newVisible = dur / clampedScale
        let anchorRatio = oldVisible > 0 ? min(max((anchorTime - viewportStart) / oldVisible, 0.15), 0.85) : 0.5
        zoomScale = clampedScale
        if clampedScale <= 1.01 {
            viewportStart = 0
        } else {
            let maxStart = max(0, dur - newVisible)
            viewportStart = min(max(0, anchorTime - newVisible * anchorRatio), maxStart)
        }
    }

    private func keepTimeInViewport(_ time: Double) {
        guard zoomScale > 1.01, player.duration > 0 else { return }
        let dur = player.duration
        let visible = dur / zoomScale
        let end = viewportStart + visible
        if time < viewportStart || time > end {
            let maxStart = max(0, dur - visible)
            viewportStart = min(max(0, time - visible * 0.25), maxStart)
        }
    }

    private func jumpMarker(direction: Int) {
        let sorted = store.visibleComments.sorted { $0.timeSeconds < $1.timeSeconds }
        guard !sorted.isEmpty else { return }
        let t = player.currentTime
        let eps = max(0.04, 0.8 / max(player.frameRate, 1))
        if direction > 0 {
            if let next = sorted.first(where: { $0.timeSeconds > t + eps }) {
                player.pause()
                player.seek(to: next.timeSeconds, exact: true)
            }
        } else {
            if let prev = sorted.last(where: { $0.timeSeconds < t - eps }) {
                player.pause()
                player.seek(to: prev.timeSeconds, exact: true)
            }
        }
    }
}

/// Isolated leaf view observing `player.currentFrame` so playback never invalidates sidebar or comment list
private struct VideoCanvasAnnotationLayer: View {
    @ObservedObject var player: FramePlayerController
    let comments: [ReviewComment]
    @ObservedObject var draft: ReviewDraftState
    let nextNumber: Int
    let onPlacePin: (CGPoint, Double) -> Void
    let onSeekComment: (ReviewComment) -> Void

    private var frameTolerance: Double {
        max(0.05, 1.2 / max(player.frameRate, 1))
    }

    private var activeFramePins: [ReviewComment] {
        let t = player.currentTime
        return comments.filter { c in
            c.hasCanvasPin && abs(c.timeSeconds - t) <= frameTolerance
        }
    }

    private var activeRanges: [ReviewComment] {
        let t = player.currentTime
        return comments.filter { c in
            guard let end = c.endTimeSeconds, c.isRange else { return false }
            return t >= c.timeSeconds - 0.02 && t <= end + 0.02
        }
    }

    var body: some View {
        GeometryReader { geo in
            let videoRect = player.fittedVideoRect(in: geo.size)

            ZStack(alignment: .topLeading) {
                // Full-canvas tap target in the exact GeometryReader coordinate space (0px drift)
                Color.clear
                    .frame(width: geo.size.width, height: geo.size.height)
                    .contentShape(Rectangle())
                    .gesture(
                        SpatialTapGesture(coordinateSpace: .local).onEnded { value in
                            guard videoRect.width > 1, videoRect.height > 1 else { return }
                            guard videoRect.contains(value.location) else { return }
                            let nx = min(max((value.location.x - videoRect.minX) / videoRect.width, 0), 1)
                            let ny = min(max((value.location.y - videoRect.minY) / videoRect.height, 0), 1)
                            onPlacePin(CGPoint(x: nx, y: ny), player.currentTime)
                        }
                    )

                // Existing pins on current frame (gestures & help MUST be before .position so hit-test stays 24x24!)
                ForEach(activeFramePins) { comment in
                    if let x = comment.annotationX, let y = comment.annotationY {
                        CanvasPinBadge(
                            number: comment.sequenceNumber,
                            color: comment.isResolved ? Color(nsColor: .systemGreen) : comment.role.badgeColor,
                            isDraft: false
                        )
                        .contentShape(Circle())
                        .onTapGesture { onSeekComment(comment) }
                        .help("#\(comment.sequenceNumber) \(comment.author)（\(comment.role.rawValue)）：\(comment.body)")
                        .position(
                            x: videoRect.minX + CGFloat(x) * videoRect.width,
                            y: videoRect.minY + CGFloat(y) * videoRect.height
                        )
                    }
                }

                // Pending draft pin
                if let pt = draft.pendingPoint {
                    CanvasPinBadge(number: nextNumber, color: Color.accentColor, isDraft: true)
                        .position(
                            x: videoRect.minX + pt.x * videoRect.width,
                            y: videoRect.minY + pt.y * videoRect.height
                        )
                        .allowsHitTesting(false)
                }

                // Minimal HUD overlays
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        if let range = draft.activeRange {
                            HUDStatusPill(
                                icon: "timeline.selection",
                                text: "段落 \(TimecodeFormatter.format(seconds: range.lowerBound, fps: player.frameRate)) – \(TimecodeFormatter.format(seconds: range.upperBound, fps: player.frameRate)) · 拖动手柄微调（Esc 取消）",
                                tint: .accentColor
                            )
                        } else if draft.pendingPoint != nil {
                            HUDStatusPill(
                                icon: "mappin.circle.fill",
                                text: "已标画面点 · 右侧输入意见回车发送（Esc 取消）",
                                tint: .accentColor
                            )
                        }

                        if activeFramePins.count > 1 {
                            HUDStatusPill(
                                icon: "mappin.and.ellipse",
                                text: "当前帧 \(activeFramePins.count) 个标点",
                                tint: .orange
                            )
                        }
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 5) {
                        ForEach(activeRanges) { rangeComment in
                            HUDStatusPill(
                                icon: "timeline.selection",
                                text: "#\(rangeComment.sequenceNumber) \(rangeComment.author)：\(rangeComment.body)",
                                tint: rangeComment.isResolved ? Color(nsColor: .systemGreen) : rangeComment.role.badgeColor
                            )
                        }
                    }
                }
                .padding(12)
                .allowsHitTesting(false)
            }
        }
    }
}

// MARK: - DaVinci / Premiere Style Dual-Track Frame Timeline & Transport

private struct NLETimelineTransportBar: View {
    @ObservedObject var player: FramePlayerController
    let comments: [ReviewComment]
    @ObservedObject var draft: ReviewDraftState
    @Binding var zoomScale: Double
    @Binding var viewportStart: Double
    let onApplyZoom: (Double) -> Void
    let onCaptureCover: () -> Void
    let onFocusComposer: () -> Void

    @State private var isScrubbing = false
    @State private var scrubSeconds: Double = 0

    private var displayedTime: Double {
        isScrubbing ? scrubSeconds : player.currentTime
    }

    private var isRangeMode: Bool {
        draft.activeRange != nil
    }

    private var visibleRange: ClosedRange<Double> {
        let dur = max(player.duration, 0.01)
        let visDur = dur / max(zoomScale, 1.0)
        let start = min(max(0, viewportStart), max(0, dur - visDur))
        return start...min(dur, start + visDur)
    }

    var body: some View {
        VStack(spacing: 0) {
            // 1. Viewport-Virtualized Dual-Track Timeline (Zero ScrollView, Handles Strictly Clamped Inside Window!)
            VStack(spacing: 6) {
                NLETimelineTrackView(
                    duration: player.duration,
                    visibleRange: visibleRange,
                    fps: player.frameRate,
                    displayedTime: displayedTime,
                    comments: comments,
                    activeRange: $draft.activeRange,
                    hoveredCommentID: $draft.hoveredCommentID,
                    onScrubChanged: { t in
                        isScrubbing = true
                        scrubSeconds = t
                        player.seek(to: t, exact: false)
                    },
                    onScrubEnded: { t in
                        isScrubbing = false
                        player.seek(to: t, exact: true)
                    },
                    onJumpToComment: { comment in
                        player.pause()
                        player.seek(to: comment.timeSeconds, exact: true)
                    }
                )
                .frame(height: 54)

                // Permanent 10pt Full-Video Minimap Navigator (Always visible so timeline height NEVER jumps!)
                NLEMinimapNavigator(
                    duration: player.duration,
                    visibleRange: visibleRange,
                    playheadTime: displayedTime,
                    comments: comments,
                    onPanToStart: { newStart in
                        guard zoomScale > 1.01 else { return }
                        let dur = max(player.duration, 0.01)
                        let visDur = dur / max(zoomScale, 1.0)
                        viewportStart = min(max(0, newStart), max(0, dur - visDur))
                    }
                )
                .frame(height: 10)
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 8)

            Divider()

            // 2. Self-Explanatory Responsive Transport Bar
            GeometryReader { barGeo in
                let isCompact = barGeo.size.width < 700

                HStack(spacing: isCompact ? 6 : 8) {
                    HStack(spacing: 4) {
                        Button { player.stepFrames(-1) } label: {
                            Image(systemName: "backward.frame.fill")
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.bordered)
                        .help("上一帧 (← / ⇧← 退 5 帧)")

                        Button { player.togglePlayback() } label: {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .frame(width: 26, height: 22)
                        }
                        .buttonStyle(.borderedProminent)
                        .help("播放/暂停 (Space / J K L)")

                        Button { player.stepFrames(1) } label: {
                            Image(systemName: "forward.frame.fill")
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.bordered)
                        .help("下一帧 (→ / ⇧→ 进 5 帧)")
                    }
                    .fixedSize()

                    // Single-line guaranteed Timecode Pill
                    HStack(spacing: 3) {
                        Text(TimecodeFormatter.format(seconds: displayedTime, fps: player.frameRate))
                            .foregroundStyle(.primary)
                        Text("/")
                            .foregroundStyle(.tertiary)
                        Text(TimecodeFormatter.format(seconds: player.duration, fps: player.frameRate))
                            .foregroundStyle(.secondary)
                        if !isCompact && !isRangeMode {
                            Text("· \(Int(player.frameRate.rounded()))fps")
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.7)
                    )

                    Spacer(minLength: 4)

                    // Self-Explanatory Range Selection Mode: Anyone can click Set In / Set Out OR drag handles!
                    if isRangeMode {
                        HStack(spacing: 5) {
                            Button("设为起点") {
                                draft.setRangeIn(player.currentTime, duration: player.duration, fps: player.frameRate)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("把当前播放位置设为段落起点 (I)")

                            Button("设为终点") {
                                draft.setRangeOut(player.currentTime, duration: player.duration, fps: player.frameRate)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("把当前播放位置设为段落终点 (O)")

                            Button("取消段落") {
                                draft.activeRange = nil
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .help("退出段落选区 (Esc / ⌥X)")
                        }
                        .fixedSize()
                    } else {
                        // Compact Zoom Buttons (Option+Wheel works across entire stage)
                        HStack(spacing: 4) {
                            Button {
                                onApplyZoom(zoomScale / 1.6)
                            } label: {
                                Image(systemName: "minus.magnifyingglass")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(zoomScale <= 1.01)
                            .help("缩小时间轴 (- 或 ⌥+滚轮)")

                            Button {
                                onApplyZoom(zoomScale * 1.6)
                            } label: {
                                Image(systemName: "plus.magnifyingglass")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(zoomScale >= 59.5)
                            .help("放大时间轴 (= 或 ⌥+滚轮)")

                            if zoomScale > 1.05 {
                                Button("全片") {
                                    onApplyZoom(1.0)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .help("恢复完整视图 (\\ 或 ⇧Z)")
                            }
                        }
                        .fixedSize()

                        Button {
                            player.pause()
                            draft.activateRange(around: player.currentTime, duration: player.duration, fps: player.frameRate)
                            onFocusComposer()
                        } label: {
                            if isCompact {
                                Image(systemName: "timeline.selection")
                            } else {
                                Label("段落批注", systemImage: "timeline.selection")
                            }
                        }
                        .buttonStyle(.bordered)
                        .fixedSize()
                        .help("标记一段视频区间提修改意见 (I / O)")

                        Button(action: onCaptureCover) {
                            if isCompact {
                                Image(systemName: "camera")
                            } else {
                                Label("截帧", systemImage: "camera")
                            }
                        }
                        .buttonStyle(.bordered)
                        .fixedSize()
                        .help("截取当前画面存入封面方案")
                    }

                    Menu {
                        ForEach([Float(0.5), 1.0, 1.5, 2.0], id: \.self) { rate in
                            Button("\(rate == 1.0 ? "1x 正常" : "\(rate)x")") {
                                player.play(rate: rate)
                            }
                        }
                    } label: {
                        Text(player.playbackRate == 1.0 ? "1x" : String(format: "%.1fx", player.playbackRate))
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .frame(minWidth: 30)
                    }
                    .menuStyle(.borderedButton)
                    .fixedSize()

                    Button {
                        player.isMuted.toggle()
                    } label: {
                        Image(systemName: player.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.bordered)
                    .fixedSize()
                    .help("静音")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
            .frame(height: 30)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .frame(height: ReviewLayoutMetrics.bottomDeckHeight)
        .background(.bar)
    }
}

/// Sleek DaVinci/PR Full-Video Minimap Navigator (drags viewport smoothly without system scrollbars)
private struct NLEMinimapNavigator: View {
    let duration: Double
    let visibleRange: ClosedRange<Double>
    let playheadTime: Double
    let comments: [ReviewComment]
    let onPanToStart: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let dur = max(duration, 0.01)
            let startFrac = min(max(visibleRange.lowerBound / dur, 0), 1)
            let spanFrac = min(max((visibleRange.upperBound - visibleRange.lowerBound) / dur, 0.02), 1)
            let thumbW = max(24, w * CGFloat(spanFrac))
            let thumbX = min(max(0, w * CGFloat(startFrac)), w - thumbW)
            let playheadX = w * CGFloat(min(max(playheadTime / dur, 0), 1))

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.09))

                // Tiny dots showing where comments sit across the full video
                ForEach(comments) { c in
                    let cx = w * CGFloat(min(max(c.timeSeconds / dur, 0), 1))
                    Circle()
                        .fill((c.isResolved ? Color(nsColor: .systemGreen) : c.role.badgeColor).opacity(0.75))
                        .frame(width: 4, height: 4)
                        .offset(x: min(max(cx - 2, 0), w - 4))
                }

                // Visible Viewport Thumb
                Capsule()
                    .fill(Color.secondary.opacity(0.42))
                    .overlay(Capsule().stroke(Color.primary.opacity(0.28), lineWidth: 0.7))
                    .frame(width: thumbW, height: 10)
                    .offset(x: thumbX)

                // Playhead micro-indicator
                Rectangle()
                    .fill(Color(nsColor: .systemRed))
                    .frame(width: 1.5, height: 10)
                    .offset(x: min(max(playheadX, 0), w - 1.5))
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { val in
                        let visDur = visibleRange.upperBound - visibleRange.lowerBound
                        let centerFrac = min(max(val.location.x / w, 0), 1)
                        let newStart = Double(centerFrac) * dur - visDur * 0.5
                        onPanToStart(newStart)
                    }
            )
        }
    }
}

private struct NLETimelineTrackView: View {
    let duration: Double
    let visibleRange: ClosedRange<Double>
    let fps: Double
    let displayedTime: Double
    let comments: [ReviewComment]
    @Binding var activeRange: ClosedRange<Double>?
    @Binding var hoveredCommentID: UUID?
    let onScrubChanged: (Double) -> Void
    let onScrubEnded: (Double) -> Void
    let onJumpToComment: (ReviewComment) -> Void

    private let rulerHeight: CGFloat = 20
    private let trackHeight: CGFloat = 34
    private let horizontalInset: CGFloat = 10

    var body: some View {
        GeometryReader { geo in
            let usableWidth = max(geo.size.width - horizontalInset * 2, 1)
            let visStart = visibleRange.lowerBound
            let visEnd = max(visibleRange.upperBound, visStart + 0.01)
            let visSpan = visEnd - visStart
            let dur = max(duration, 0.01)
            let isDimmed = (activeRange != nil)

            let xForTime: (Double) -> CGFloat = { t in
                horizontalInset + usableWidth * CGFloat((t - visStart) / visSpan)
            }
            let clampedTimeForX: (CGFloat) -> Double = { x in
                let frac = min(max((x - horizontalInset) / usableWidth, 0), 1)
                return min(max(visStart + Double(frac) * visSpan, 0), dur)
            }

            let playheadVisible = (displayedTime >= visStart - 0.01 && displayedTime <= visEnd + 0.01)
            let playheadX = min(max(xForTime(displayedTime), horizontalInset), horizontalInset + usableWidth)

            ZStack(alignment: .topLeading) {
                // 1. Single GPU Canvas drawing ONLY visible viewport ticks (0 offscreen work even on 1.5h @ 60x!)
                Canvas { ctx, size in
                    let trackTop = rulerHeight
                    let trackRect = CGRect(x: 0, y: trackTop, width: size.width, height: trackHeight)

                    ctx.fill(
                        Path(CGRect(x: 0, y: 0, width: size.width, height: rulerHeight)),
                        with: .color(Color.primary.opacity(0.04))
                    )

                    ctx.fill(
                        Path(roundedRect: trackRect, cornerRadius: 5),
                        with: .color(Color.black.opacity(0.28))
                    )
                    ctx.stroke(
                        Path(roundedRect: trackRect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 5),
                        with: .color(Color(nsColor: .separatorColor).opacity(0.45)),
                        lineWidth: 0.8
                    )

                    let majorStep = chooseMajorTickInterval(visibleDuration: visSpan, width: usableWidth)
                    let minorCount = 5
                    let minorStep = majorStep / Double(minorCount)
                    let firstIndex = max(0, Int(floor(visStart / minorStep)))
                    let lastIndex = Int(ceil(visEnd / minorStep))

                    for idx in firstIndex...max(firstIndex, lastIndex) {
                        let t = Double(idx) * minorStep
                        guard t >= visStart - 0.0001 && t <= visEnd + 0.0001 else { continue }
                        let x = horizontalInset + usableWidth * CGFloat((t - visStart) / visSpan)
                        let isMajor = (idx % minorCount == 0)
                        let tickH: CGFloat = isMajor ? 8 : 4
                        var p = Path()
                        p.move(to: CGPoint(x: x, y: rulerHeight - tickH))
                        p.addLine(to: CGPoint(x: x, y: rulerHeight))
                        ctx.stroke(
                            p,
                            with: .color(Color.secondary.opacity(isMajor ? 0.65 : 0.30)),
                            lineWidth: isMajor ? 1.0 : 0.7
                        )

                        if isMajor && x < size.width - 42 {
                            let label = rulerTimeLabel(t, showHours: dur >= 3600)
                            ctx.draw(
                                Text(label)
                                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                                    .foregroundStyle(.secondary),
                                at: CGPoint(x: x + 3, y: 2),
                                anchor: .topLeading
                            )
                        }
                    }

                    // Played progress bar clipped to visible viewport
                    if displayedTime > visStart {
                        let playedW = max(0, playheadX - horizontalInset)
                        let playedRect = CGRect(x: horizontalInset, y: trackTop + trackHeight - 4, width: playedW, height: 3)
                        ctx.fill(
                            Path(roundedRect: playedRect, cornerRadius: 1.5),
                            with: .color(isDimmed ? Color.secondary.opacity(0.28) : Color.accentColor.opacity(0.55))
                        )
                    }
                }
                .allowsHitTesting(false)

                // 2. Full-Area Scrubbing Layer
                Color.white.opacity(0.001)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .contentShape(Rectangle())
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named("NLETimelineSpace"))
                            .onChanged { value in
                                onScrubChanged(clampedTimeForX(value.location.x))
                            }
                            .onEnded { value in
                                onScrubEnded(clampedTimeForX(value.location.x))
                            }
                    )

                // 3. Existing Range Comment Bars (filtered to visible viewport)
                ForEach(comments.filter { c in
                    guard let end = c.endTimeSeconds, c.isRange else { return false }
                    return end >= visStart && c.timeSeconds <= visEnd
                }) { comment in
                    if let end = comment.endTimeSeconds {
                        let sx = max(horizontalInset, xForTime(comment.timeSeconds))
                        let ex = min(horizontalInset + usableWidth, xForTime(end))
                        let w = max(8, ex - sx)
                        let baseColor = comment.isResolved ? Color(nsColor: .systemGreen) : comment.role.badgeColor
                        let isHighlighted = hoveredCommentID == comment.id || (displayedTime >= comment.timeSeconds - 0.02 && displayedTime <= end + 0.02)

                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(baseColor.opacity(isDimmed ? 0.14 : (isHighlighted ? 0.52 : 0.30)))
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .strokeBorder(baseColor.opacity(isDimmed ? 0.25 : (isHighlighted ? 0.95 : 0.72)), lineWidth: isHighlighted ? 1.5 : 1)

                            HStack {
                                Rectangle().fill(baseColor.opacity(isDimmed ? 0.35 : 0.95)).frame(width: 2)
                                Spacer()
                                Rectangle().fill(baseColor.opacity(isDimmed ? 0.35 : 0.95)).frame(width: 2)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                        }
                        .frame(width: w, height: 15)
                        .contentShape(Rectangle())
                        .onHover { hovering in
                            hoveredCommentID = hovering ? comment.id : nil
                        }
                        .onTapGesture {
                            onJumpToComment(comment)
                        }
                        .help("#\(comment.sequenceNumber) \(TimecodeFormatter.format(seconds: comment.timeSeconds, fps: fps))–\(TimecodeFormatter.format(seconds: end, fps: fps)) · \(comment.author)：\(comment.body)")
                        .offset(x: sx, y: rulerHeight + 12)
                    }
                }

                // 4. Existing Single-Frame / Pin Comments as DaVinci Bookmark Flags (filtered to visible viewport)
                ForEach(comments.filter { !$0.isRange && $0.timeSeconds >= visStart && $0.timeSeconds <= visEnd }) { comment in
                    let mx = xForTime(comment.timeSeconds)
                    let baseColor = comment.isResolved ? Color(nsColor: .systemGreen) : comment.role.badgeColor
                    let isHighlighted = hoveredCommentID == comment.id || abs(comment.timeSeconds - displayedTime) <= max(0.06, 1.2 / max(fps, 1))

                    NLEMarkerFlag(
                        number: comment.sequenceNumber,
                        color: isDimmed ? Color.secondary.opacity(0.45) : baseColor,
                        highlighted: isHighlighted && !isDimmed
                    )
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        hoveredCommentID = hovering ? comment.id : nil
                    }
                    .onTapGesture {
                        onJumpToComment(comment)
                    }
                    .help("#\(comment.sequenceNumber) \(TimecodeFormatter.format(seconds: comment.timeSeconds, fps: fps)) · \(comment.author)：\(comment.body)")
                    .position(x: mx, y: rulerHeight + 10)
                }

                // 5. Active Range Selection Overlay (Strictly Clamped to Viewport — Physically Cannot Drag Out of Window!)
                if let range = activeRange {
                    let rawSX = xForTime(range.lowerBound)
                    let rawEX = xForTime(range.upperBound)
                    let sx = min(max(rawSX, horizontalInset), horizontalInset + usableWidth)
                    let ex = min(max(rawEX, horizontalInset), horizontalInset + usableWidth)
                    let selW = max(14, ex - sx)

                    if sx > 0 {
                        Rectangle()
                            .fill(Color.black.opacity(0.50))
                            .frame(width: sx, height: trackHeight)
                            .offset(x: 0, y: rulerHeight)
                            .allowsHitTesting(false)
                    }

                    if ex < geo.size.width {
                        Rectangle()
                            .fill(Color.black.opacity(0.50))
                            .frame(width: max(0, geo.size.width - ex), height: trackHeight)
                            .offset(x: ex, y: rulerHeight)
                            .allowsHitTesting(false)
                    }

                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.accentColor.opacity(0.32))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(Color.accentColor, lineWidth: 2)
                        )
                        .frame(width: selW, height: trackHeight - 2)
                        .offset(x: sx, y: rulerHeight + 1)
                        .allowsHitTesting(false)

                    if range.lowerBound >= visStart - 0.01 && range.lowerBound <= visEnd + 0.01 {
                        RangeDragHandle(isLeading: true)
                            .frame(width: 14, height: trackHeight - 2)
                            .highPriorityGesture(
                                DragGesture(minimumDistance: 0, coordinateSpace: .named("NLETimelineSpace"))
                                    .onChanged { val in
                                        let candidate = TimecodeFormatter.snap(clampedTimeForX(val.location.x), fps: fps)
                                        let minGap = 1.0 / max(fps, 1)
                                        let clamped = min(candidate, range.upperBound - minGap)
                                        activeRange = max(0, clamped)...range.upperBound
                                        onScrubChanged(max(0, clamped))
                                    }
                                    .onEnded { _ in
                                        if let cur = activeRange { onScrubEnded(cur.lowerBound) }
                                    }
                            )
                            .help("拖动调整段落起点")
                            .position(x: sx, y: rulerHeight + trackHeight / 2)
                    }

                    if range.upperBound >= visStart - 0.01 && range.upperBound <= visEnd + 0.01 {
                        RangeDragHandle(isLeading: false)
                            .frame(width: 14, height: trackHeight - 2)
                            .highPriorityGesture(
                                DragGesture(minimumDistance: 0, coordinateSpace: .named("NLETimelineSpace"))
                                    .onChanged { val in
                                        let candidate = TimecodeFormatter.snap(clampedTimeForX(val.location.x), fps: fps)
                                        let minGap = 1.0 / max(fps, 1)
                                        let clamped = max(candidate, range.lowerBound + minGap)
                                        activeRange = range.lowerBound...min(dur, clamped)
                                        onScrubChanged(min(dur, clamped))
                                    }
                                    .onEnded { _ in
                                        if let cur = activeRange { onScrubEnded(cur.upperBound) }
                                    }
                            )
                            .help("拖动调整段落终点")
                            .position(x: min(sx + selW, horizontalInset + usableWidth), y: rulerHeight + trackHeight / 2)
                    }
                }

                // 6. Full-Height NLE Playhead
                if playheadVisible {
                    NLEPlayheadView(totalHeight: rulerHeight + trackHeight)
                        .position(x: playheadX, y: (rulerHeight + trackHeight) / 2)
                        .allowsHitTesting(false)
                }
            }
            .coordinateSpace(name: "NLETimelineSpace")
            .clipped()
        }
    }

    private func chooseMajorTickInterval(visibleDuration: Double, width: CGFloat) -> Double {
        let candidates: [Double] = [0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800]
        let maxLabels = max(2, Int(width / 82))
        for step in candidates {
            if visibleDuration / step <= Double(maxLabels) {
                return step
            }
        }
        return 1800
    }

    private func rulerTimeLabel(_ seconds: Double, showHours: Bool) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if showHours {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }
}

private struct NLEMarkerFlag: View {
    let number: Int
    let color: Color
    let highlighted: Bool

    var body: some View {
        ZStack {
            MarkerBookmarkShape()
                .fill(color)
                .overlay(
                    MarkerBookmarkShape()
                        .stroke(.white.opacity(highlighted ? 1.0 : 0.8), lineWidth: highlighted ? 1.4 : 0.8)
                )
            Text("\(number)")
                .font(.system(size: 8.5, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .offset(y: -1.5)
        }
        .frame(width: 15, height: 18)
        .scaleEffect(highlighted ? 1.18 : 1.0)
        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
    }
}

private struct MarkerBookmarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let r: CGFloat = 3
        let tipY = rect.maxY
        let shoulderY = rect.maxY - 5
        p.move(to: CGPoint(x: rect.minX + r, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + r), control: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: shoulderY))
        p.addLine(to: CGPoint(x: rect.midX, y: tipY))
        p.addLine(to: CGPoint(x: rect.minX, y: shoulderY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        p.addQuadCurve(to: CGPoint(x: rect.minX + r, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        p.closeSubpath()
        return p
    }
}

private struct RangeDragHandle: View {
    let isLeading: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                .fill(Color.accentColor)
                .shadow(color: .black.opacity(0.35), radius: 2)
            Image(systemName: isLeading ? "chevron.compact.left" : "chevron.compact.right")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
        }
        .contentShape(Rectangle().inset(by: -4))
    }
}

private struct NLEPlayheadView: View {
    let totalHeight: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            MarkerBookmarkShape()
                .fill(Color(nsColor: .systemRed))
                .frame(width: 11, height: 11)
            Rectangle()
                .fill(Color(nsColor: .systemRed))
                .frame(width: 1.5, height: max(0, totalHeight - 11))
        }
        .frame(width: 12, height: totalHeight)
    }
}

// MARK: - 2. Cover Variants Stage (2–3 Cover Comparison & Point Annotations)

struct CoverVariantsStageView: View {
    @EnvironmentObject private var store: LiteReviewStore
    @ObservedObject var draft: ReviewDraftState
    let onFocusComposer: () -> Void

    @State private var isDropTargeted = false

    private var activeCover: CoverVariantItem? {
        if let name = draft.activeCoverFilename,
           let found = store.covers.first(where: { $0.filename == name }) {
            return found
        }
        return store.covers.first
    }

    var body: some View {
        VStack(spacing: 0) {
            if store.covers.isEmpty {
                ContentUnavailableView {
                    Label("暂无封面方案", systemImage: "photo.on.rectangle.angled")
                } description: {
                    Text("直接拖入封面图，或点击下方导入 / 截帧")
                } actions: {
                    HStack(spacing: 10) {
                        Button {
                            store.captureCurrentFrameAsCover()
                        } label: {
                            Label("从当前视频截帧", systemImage: "camera")
                        }
                        .buttonStyle(.bordered)

                        Button {
                            pickCoverFiles()
                        } label: {
                            Label("导入封面图…", systemImage: "photo.badge.plus")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if let cover = activeCover {
                    CoverInteractiveCanvas(
                        cover: cover,
                        pins: store.documentState.coverPins.filter { $0.coverFilename == cover.filename },
                        isSelectedFinal: store.documentState.selectedCoverFilename == cover.filename,
                        draft: draft,
                        nextNumber: store.documentState.coverPins.count + 1,
                        onSelectFinal: {
                            let isAlready = store.documentState.selectedCoverFilename == cover.filename
                            store.selectFinalCover(isAlready ? nil : cover.filename)
                        },
                        onPlacePin: { pt in
                            draft.activeCoverFilename = cover.filename
                            draft.pendingCoverPoint = pt
                            onFocusComposer()
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                Divider()

                HStack(spacing: 0) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(Array(store.covers.enumerated()), id: \.element.id) { idx, cover in
                                let isActive = activeCover?.filename == cover.filename
                                let isChosen = store.documentState.selectedCoverFilename == cover.filename
                                let pinCount = store.documentState.coverPins.filter { $0.coverFilename == cover.filename && !$0.isResolved }.count

                                VStack(alignment: .leading, spacing: 5) {
                                    ZStack(alignment: .topTrailing) {
                                        CoverThumbnailImage(url: cover.url)
                                            .frame(width: 168, height: 96)
                                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                    .strokeBorder(
                                                        isChosen ? Color(nsColor: .systemGreen) : (isActive ? Color.accentColor : Color(nsColor: .separatorColor)),
                                                        lineWidth: (isChosen || isActive) ? 2 : 0.8
                                                    )
                                            )

                                        if isChosen {
                                            Label("最终选用", systemImage: "checkmark.circle.fill")
                                                .font(.system(size: 9.5, weight: .semibold))
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color(nsColor: .systemGreen), in: Capsule())
                                                .padding(6)
                                        }
                                    }

                                    HStack(spacing: 4) {
                                        Text("方案 \(idx + 1) · \(cover.filename)")
                                            .font(.system(size: 11, weight: isActive ? .semibold : .regular))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer(minLength: 2)
                                        if pinCount > 0 {
                                            Text("\(pinCount)")
                                                .font(.system(size: 9.5, weight: .bold))
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(.orange, in: Capsule())
                                        }
                                    }
                                    .frame(width: 168)
                                }
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    draft.activeCoverFilename = cover.filename
                                    draft.clearCoverDraft()
                                }
                                .contextMenu {
                                    Button(isChosen ? "取消最终选用" : "设为最终封面") {
                                        store.selectFinalCover(isChosen ? nil : cover.filename)
                                    }
                                    Button("下载此封面到本地…") {
                                        store.downloadCoversToLocal([cover])
                                    }
                                    Divider()
                                    Button("删除此封面", role: .destructive) {
                                        store.deleteCover(cover)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }

                    Divider()

                    VStack(spacing: 6) {
                        Button {
                            pickCoverFiles()
                        } label: {
                            Label("导入封面", systemImage: "photo.badge.plus")
                                .frame(width: 88)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button {
                            store.captureCurrentFrameAsCover()
                        } label: {
                            Label("视频截帧", systemImage: "camera")
                                .frame(width: 88)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Menu {
                            if let current = activeCover {
                                Button("下载当前封面…") {
                                    store.downloadCoversToLocal([current])
                                }
                            }
                            if store.covers.count > 1 {
                                Button("下载全部封面 (\(store.covers.count) 张)…") {
                                    store.downloadCoversToLocal(store.covers)
                                }
                            }
                        } label: {
                            Label("下载封面", systemImage: "arrow.down.circle")
                                .frame(width: 88)
                        }
                        .menuStyle(.borderedButton)
                        .controlSize(.small)
                        .disabled(store.isDownloading)
                    }
                    .padding(.horizontal, 12)
                }
                .frame(height: ReviewLayoutMetrics.bottomDeckHeight)
                .background(.bar)
            }
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(Color.accentColor.opacity(0.08))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty else { return false }
            store.importCoverFiles(urls)
            return true
        } isTargeted: { isDropTargeted = $0 }
        .onChange(of: store.covers) { _, list in
            if draft.activeCoverFilename == nil || !list.contains(where: { $0.filename == draft.activeCoverFilename }) {
                draft.activeCoverFilename = list.first?.filename
            }
        }
        .onAppear {
            if draft.activeCoverFilename == nil {
                draft.activeCoverFilename = store.covers.first?.filename
            }
        }
    }

    private func pickCoverFiles() {
        let panel = NSOpenPanel()
        panel.title = "导入封面方案（可多选 2–3 张）"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            store.importCoverFiles(panel.urls)
        }
    }
}

private struct CoverInteractiveCanvas: View {
    let cover: CoverVariantItem
    let pins: [CoverAnnotationPin]
    let isSelectedFinal: Bool
    @ObservedObject var draft: ReviewDraftState
    let nextNumber: Int
    let onSelectFinal: () -> Void
    let onPlacePin: (CGPoint) -> Void

    @State private var image: NSImage?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.opacity(0.92)

            GeometryReader { geo in
                if let img = image {
                    let imgRect = fittedRect(imageSize: img.size, in: geo.size)
                    ZStack(alignment: .topLeading) {
                        Image(nsImage: img)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: imgRect.width, height: imgRect.height)
                            .offset(x: imgRect.minX, y: imgRect.minY)
                            .allowsHitTesting(false)

                        Color.clear
                            .frame(width: geo.size.width, height: geo.size.height)
                            .contentShape(Rectangle())
                            .gesture(
                                SpatialTapGesture(coordinateSpace: .local).onEnded { value in
                                    guard imgRect.width > 1, imgRect.height > 1 else { return }
                                    guard imgRect.contains(value.location) else { return }
                                    let nx = min(max((value.location.x - imgRect.minX) / imgRect.width, 0), 1)
                                    let ny = min(max((value.location.y - imgRect.minY) / imgRect.height, 0), 1)
                                    onPlacePin(CGPoint(x: nx, y: ny))
                                }
                            )

                        ForEach(pins) { pin in
                            CanvasPinBadge(
                                number: pin.sequenceNumber,
                                color: pin.isResolved ? Color(nsColor: .systemGreen) : pin.role.badgeColor,
                                isDraft: false
                            )
                            .help("#\(pin.sequenceNumber) \(pin.author)：\(pin.body)")
                            .position(
                                x: imgRect.minX + CGFloat(pin.x) * imgRect.width,
                                y: imgRect.minY + CGFloat(pin.y) * imgRect.height
                            )
                        }

                        if let pt = draft.pendingCoverPoint, draft.activeCoverFilename == cover.filename {
                            CanvasPinBadge(number: nextNumber, color: Color.accentColor, isDraft: true)
                                .position(
                                    x: imgRect.minX + pt.x * imgRect.width,
                                    y: imgRect.minY + pt.y * imgRect.height
                                )
                                .allowsHitTesting(false)
                        }
                    }
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .padding(16)

            Button(action: onSelectFinal) {
                Label(
                    isSelectedFinal ? "已选为最终封面" : "选用此版封面",
                    systemImage: isSelectedFinal ? "checkmark.circle.fill" : "checkmark.circle"
                )
            }
            .buttonStyle(.borderedProminent)
            .tint(isSelectedFinal ? Color(nsColor: .systemGreen) : Color.accentColor)
            .controlSize(.small)
            .padding(14)
        }
        .task(id: cover.url) {
            let url = cover.url
            let cg = await Task.detached(priority: .userInitiated) {
                decodeCoverCGImage(url: url, maxPixelSize: 2200)
            }.value
            image = cg.map { NSImage(cgImage: $0, size: CGSize(width: $0.width, height: $0.height)) }
        }
    }

    private func fittedRect(imageSize: CGSize, in container: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, container.width > 0, container.height > 0 else {
            return CGRect(origin: .zero, size: container)
        }
        let scale = min(container.width / imageSize.width, container.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(x: (container.width - w) * 0.5, y: (container.height - h) * 0.5, width: w, height: h)
    }
}

private struct CoverThumbnailImage: View {
    let url: URL
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Color(nsColor: .controlBackgroundColor)
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "photo")
                    .foregroundStyle(.tertiary)
            }
        }
        .task(id: url) {
            let u = url
            let cg = await Task.detached(priority: .utility) {
                decodeCoverCGImage(url: u, maxPixelSize: 420)
            }.value
            image = cg.map { NSImage(cgImage: $0, size: CGSize(width: $0.width, height: $0.height)) }
        }
    }
}

private func decodeCoverCGImage(url: URL, maxPixelSize: Int) -> CGImage? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let opts: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
    ]
    return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
}

// MARK: - Shared Visual Badges

struct CanvasPinBadge: View {
    let number: Int
    let color: Color
    let isDraft: Bool

    var body: some View {
        Text("\(number)")
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: 24, height: 24)
            .background(color, in: Circle())
            .overlay(Circle().stroke(.white, lineWidth: isDraft ? 2 : 1.5))
            .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
            .scaleEffect(isDraft ? 1.12 : 1.0)
    }
}

private struct HUDStatusPill: View {
    let icon: String
    let text: String
    let tint: Color

    var body: some View {
        Label(text, systemImage: icon)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.black.opacity(0.72), in: Capsule())
            .overlay(Capsule().stroke(tint.opacity(0.75), lineWidth: 1))
    }
}
