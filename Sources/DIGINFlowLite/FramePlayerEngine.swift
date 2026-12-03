import AVFoundation
import AppKit
import SwiftUI

// MARK: - Performance-First Frame-Accurate Player Engine

@MainActor
final class FramePlayerController: ObservableObject {
    let player = AVPlayer()

    @Published private(set) var currentURL: URL?
    @Published private(set) var duration: Double = 0
    @Published private(set) var frameRate: Double = 25
    @Published private(set) var videoNaturalSize: CGSize = CGSize(width: 1920, height: 1080)
    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var playbackRate: Float = 1.0
    @Published var isMuted: Bool = false {
        didSet { player.isMuted = isMuted }
    }

    /// Only updates when the quantized frame index changes (zero unnecessary SwiftUI invalidations)
    @Published private(set) var currentFrame: Int = 0
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var isLoadingVideo: Bool = false
    /// Exact pixel-accurate video display rect reported directly by AVPlayerLayer.videoRect
    @Published var actualVideoRect: CGRect = .zero

    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var presentationSizeObservation: NSKeyValueObservation?
    private var loadTask: Task<Void, Never>?

    // Single-flight Seek Coalescing Lock (Apple WWDC AVFoundation best practice)
    private var isSeekInProgress = false
    private var pendingSeekTarget: (time: Double, exact: Bool)?

    init() {
        player.actionAtItemEnd = .pause
        setupObservers()
    }

    deinit {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
    }

    private func setupObservers() {
        // 30Hz periodic observer only fires while playing; paused = 0% CPU
        let interval = CMTime(value: 1, timescale: 30)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self, !self.isSeekInProgress else { return }
                self.publishTimeIfChanged(time.seconds)
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self,
                      let endedItem = note.object as? AVPlayerItem,
                      endedItem === self.player.currentItem else { return }
                self.isPlaying = false
                self.playbackRate = 1.0
            }
        }
    }

    func load(url: URL?, startAt seconds: Double? = nil) {
        loadTask?.cancel()
        player.pause()
        isPlaying = false
        playbackRate = 1.0
        isSeekInProgress = false
        pendingSeekTarget = nil

        guard let url else {
            currentURL = nil
            player.replaceCurrentItem(with: nil)
            duration = 0
            currentTime = 0
            currentFrame = 0
            isLoadingVideo = false
            return
        }

        currentURL = url
        isLoadingVideo = true
        actualVideoRect = .zero

        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 2.0
        presentationSizeObservation?.invalidate()
        presentationSizeObservation = item.observe(\.presentationSize, options: [.new]) { [weak self] item, _ in
            let size = item.presentationSize
            guard size.width > 0, size.height > 0 else { return }
            Task { @MainActor [weak self] in
                self?.videoNaturalSize = size
            }
        }
        player.replaceCurrentItem(with: item)

        loadTask = Task { [weak self] in
            let asset = AVURLAsset(url: url)
            let loadedDuration = (try? await asset.load(.duration).seconds) ?? 0
            var loadedFPS = 25.0
            var loadedSize = CGSize(width: 1920, height: 1080)

            if let track = try? await asset.loadTracks(withMediaType: .video).first {
                if let nominal = try? await track.load(.nominalFrameRate), nominal > 0 {
                    loadedFPS = Double(nominal)
                }
                if let natural = try? await track.load(.naturalSize),
                   let transform = try? await track.load(.preferredTransform) {
                    let transformed = natural.applying(transform)
                    let w = abs(transformed.width)
                    let h = abs(transformed.height)
                    if w > 0, h > 0 {
                        loadedSize = CGSize(width: w, height: h)
                    }
                }
            }

            guard !Task.isCancelled, let self, self.currentURL == url else { return }
            self.duration = loadedDuration.isFinite ? max(0, loadedDuration) : 0
            self.frameRate = loadedFPS
            self.videoNaturalSize = loadedSize
            self.isLoadingVideo = false

            if let startAt = seconds, startAt > 0 {
                self.seek(to: min(startAt, self.duration), exact: true)
            } else {
                self.publishTimeIfChanged(0, force: true)
            }
        }
    }

    func togglePlayback() {
        if isPlaying {
            pause()
        } else {
            if duration > 0 && currentTime >= duration - (1.0 / max(frameRate, 1)) {
                seek(to: 0, exact: true)
            }
            play(rate: 1.0)
        }
    }

    func play(rate: Float = 1.0) {
        guard currentURL != nil else { return }
        playbackRate = rate
        player.rate = rate
        isPlaying = (rate != 0)
    }

    func pause() {
        player.pause()
        isPlaying = false
        playbackRate = 1.0
        publishTimeIfChanged(player.currentTime().seconds, force: true)
    }

    func stepFrames(_ delta: Int) {
        pause()
        let fps = max(frameRate, 1)
        let targetFrame = max(0, currentFrame + delta)
        let targetSeconds = min(duration, Double(targetFrame) / fps)
        seek(to: targetSeconds, exact: true)
    }

    /// J / K / L NLE Shuttle Control
    func shuttleBackward() {
        if playbackRate > -1 { play(rate: -1) }
        else if playbackRate > -2 { play(rate: -2) }
        else { play(rate: -4) }
    }

    func shuttleForward() {
        if !isPlaying || playbackRate < 1 { play(rate: 1) }
        else if playbackRate < 2 { play(rate: 2) }
        else { play(rate: 4) }
    }

    /// Coalesced Seek: smooth during fast scrubbing, frame-exact on release / step
    func seek(to seconds: Double, exact: Bool) {
        guard currentURL != nil else { return }
        let clamped = min(max(0, seconds), max(duration, seconds))
        let snapped = exact ? TimecodeFormatter.snap(clamped, fps: frameRate) : clamped
        publishTimeIfChanged(snapped, force: exact)

        if isSeekInProgress {
            pendingSeekTarget = (snapped, exact)
            return
        }
        performSeek(to: snapped, exact: exact)
    }

    private func performSeek(to seconds: Double, exact: Bool) {
        isSeekInProgress = true
        let targetTime = CMTime(seconds: seconds, preferredTimescale: 60_000)
        let tolerance: CMTime = exact
            ? .zero
            : CMTime(seconds: 0.08, preferredTimescale: 600)

        player.seek(to: targetTime, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSeekInProgress = false
                if let pending = self.pendingSeekTarget {
                    self.pendingSeekTarget = nil
                    self.performSeek(to: pending.time, exact: pending.exact)
                } else {
                    self.publishTimeIfChanged(self.player.currentTime().seconds, force: exact)
                }
            }
        }
    }

    private func publishTimeIfChanged(_ rawSeconds: Double, force: Bool = false) {
        guard rawSeconds.isFinite else { return }
        let clamped = min(max(0, rawSeconds), max(duration, rawSeconds))
        let fps = max(frameRate, 1)
        let quantizedFrame = max(0, Int((clamped * fps).rounded()))
        if force || quantizedFrame != currentFrame {
            currentFrame = quantizedFrame
            currentTime = Double(quantizedFrame) / fps
        }
    }

    /// Compute the exact displayed video rectangle inside a container size (prefers AVPlayerLayer.videoRect)
    func fittedVideoRect(in containerSize: CGSize) -> CGRect {
        if actualVideoRect.width > 1, actualVideoRect.height > 1,
           actualVideoRect.maxX <= containerSize.width + 2,
           actualVideoRect.maxY <= containerSize.height + 2 {
            return actualVideoRect
        }
        guard containerSize.width > 0, containerSize.height > 0,
              videoNaturalSize.width > 0, videoNaturalSize.height > 0 else {
            return CGRect(origin: .zero, size: containerSize)
        }
        let scale = min(
            containerSize.width / videoNaturalSize.width,
            containerSize.height / videoNaturalSize.height
        )
        let w = videoNaturalSize.width * scale
        let h = videoNaturalSize.height * scale
        return CGRect(
            x: (containerSize.width - w) * 0.5,
            y: (containerSize.height - h) * 0.5,
            width: w,
            height: h
        )
    }
}

// MARK: - Zero-Overhead GPU AVPlayerLayer Surface

struct LitePlayerLayerSurface: NSViewRepresentable {
    let player: AVPlayer
    let onVideoRectChanged: (CGRect) -> Void

    func makeNSView(context: Context) -> LitePlayerLayerNSView {
        let view = LitePlayerLayerNSView()
        view.player = player
        view.onVideoRectChanged = onVideoRectChanged
        return view
    }

    func updateNSView(_ nsView: LitePlayerLayerNSView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
        nsView.onVideoRectChanged = onVideoRectChanged
        nsView.reportVideoRectIfNeeded()
    }
}

final class LitePlayerLayerNSView: NSView {
    private let playerLayer = AVPlayerLayer()
    private var videoRectObservation: NSKeyValueObservation?
    private var lastReportedRect: CGRect = .zero
    var onVideoRectChanged: ((CGRect) -> Void)?

    var player: AVPlayer? {
        get { playerLayer.player }
        set { playerLayer.player = newValue }
    }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(playerLayer)

        videoRectObservation = playerLayer.observe(\.videoRect, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.reportVideoRectIfNeeded()
            }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
        reportVideoRectIfNeeded()
    }

    func reportVideoRectIfNeeded() {
        let vr = playerLayer.videoRect
        guard vr.width > 1, vr.height > 1 else { return }
        // Convert from layer coordinates (bottom-left if unflipped, top-left if flipped) to SwiftUI top-left space
        let swiftUIRect: CGRect
        if playerLayer.isGeometryFlipped {
            swiftUIRect = vr
        } else {
            swiftUIRect = CGRect(
                x: vr.minX,
                y: bounds.height - vr.maxY,
                width: vr.width,
                height: vr.height
            )
        }
        if abs(swiftUIRect.minX - lastReportedRect.minX) > 0.5 ||
           abs(swiftUIRect.minY - lastReportedRect.minY) > 0.5 ||
           abs(swiftUIRect.width - lastReportedRect.width) > 0.5 ||
           abs(swiftUIRect.height - lastReportedRect.height) > 0.5 {
            lastReportedRect = swiftUIRect
            onVideoRectChanged?(swiftUIRect)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

// MARK: - NLE / Premiere Pro Keyboard & Scroll-Wheel Monitor (Respects Text Input Focus)

struct ReviewKeyboardMonitor: NSViewRepresentable {
    let onSpace: () -> Void
    let onStepFrame: (Int) -> Void
    let onShuttleBackward: () -> Void
    let onPause: () -> Void
    let onShuttleForward: () -> Void
    let onSetRangeIn: () -> Void
    let onSetRangeOut: () -> Void
    let onClearRange: () -> Void
    let onZoomIn: () -> Void
    let onZoomOut: () -> Void
    let onZoomFit: () -> Void
    let onJumpMarker: (Int) -> Void
    let onEscape: () -> Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.update(
            onSpace: onSpace,
            onStepFrame: onStepFrame,
            onShuttleBackward: onShuttleBackward,
            onPause: onPause,
            onShuttleForward: onShuttleForward,
            onSetRangeIn: onSetRangeIn,
            onSetRangeOut: onSetRangeOut,
            onClearRange: onClearRange,
            onZoomIn: onZoomIn,
            onZoomOut: onZoomOut,
            onZoomFit: onZoomFit,
            onJumpMarker: onJumpMarker,
            onEscape: onEscape
        )
        context.coordinator.installIfNeeded()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.update(
            onSpace: onSpace,
            onStepFrame: onStepFrame,
            onShuttleBackward: onShuttleBackward,
            onPause: onPause,
            onShuttleForward: onShuttleForward,
            onSetRangeIn: onSetRangeIn,
            onSetRangeOut: onSetRangeOut,
            onClearRange: onClearRange,
            onZoomIn: onZoomIn,
            onZoomOut: onZoomOut,
            onZoomFit: onZoomFit,
            onJumpMarker: onJumpMarker,
            onEscape: onEscape
        )
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.remove()
    }

    final class Coordinator {
        private var monitor: Any?
        private var onSpace: (() -> Void)?
        private var onStepFrame: ((Int) -> Void)?
        private var onShuttleBackward: (() -> Void)?
        private var onPause: (() -> Void)?
        private var onShuttleForward: (() -> Void)?
        private var onSetRangeIn: (() -> Void)?
        private var onSetRangeOut: (() -> Void)?
        private var onClearRange: (() -> Void)?
        private var onZoomIn: (() -> Void)?
        private var onZoomOut: (() -> Void)?
        private var onZoomFit: (() -> Void)?
        private var onJumpMarker: ((Int) -> Void)?
        private var onEscape: (() -> Bool)?

        func update(
            onSpace: @escaping () -> Void,
            onStepFrame: @escaping (Int) -> Void,
            onShuttleBackward: @escaping () -> Void,
            onPause: @escaping () -> Void,
            onShuttleForward: @escaping () -> Void,
            onSetRangeIn: @escaping () -> Void,
            onSetRangeOut: @escaping () -> Void,
            onClearRange: @escaping () -> Void,
            onZoomIn: @escaping () -> Void,
            onZoomOut: @escaping () -> Void,
            onZoomFit: @escaping () -> Void,
            onJumpMarker: @escaping (Int) -> Void,
            onEscape: @escaping () -> Bool
        ) {
            self.onSpace = onSpace
            self.onStepFrame = onStepFrame
            self.onShuttleBackward = onShuttleBackward
            self.onPause = onPause
            self.onShuttleForward = onShuttleForward
            self.onSetRangeIn = onSetRangeIn
            self.onSetRangeOut = onSetRangeOut
            self.onClearRange = onClearRange
            self.onZoomIn = onZoomIn
            self.onZoomOut = onZoomOut
            self.onZoomFit = onZoomFit
            self.onJumpMarker = onJumpMarker
            self.onEscape = onEscape
        }

        func installIfNeeded() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                if let responder = event.window?.firstResponder,
                   responder is NSText || responder is NSTextField {
                    if event.keyCode == 53 {
                        event.window?.makeFirstResponder(nil)
                        _ = self.onEscape?()
                        return nil
                    }
                    return event
                }

                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                let char = event.charactersIgnoringModifiers?.lowercased() ?? ""

                // Cmd + = / - (Zoom In / Out)
                if flags == .command {
                    if char == "=" || char == "+" {
                        self.onZoomIn?()
                        return nil
                    }
                    if char == "-" {
                        self.onZoomOut?()
                        return nil
                    }
                    return event
                }

                // Option + X (Premiere Pro: Clear In and Out)
                if flags == .option && char == "x" {
                    self.onClearRange?()
                    return nil
                }

                // Shift + Z (DaVinci / FCPX: Fit Timeline to View)
                if flags == .shift && char == "z" {
                    self.onZoomFit?()
                    return nil
                }

                if flags.contains(.command) || flags.contains(.control) || flags.contains(.option) {
                    return event
                }

                switch event.keyCode {
                case 49: // Space
                    self.onSpace?()
                    return nil
                case 53: // Esc
                    if self.onEscape?() == true { return nil }
                case 123: // Left Arrow: ±1 frame, Shift+Left: ±5 frames (Premiere Pro standard)
                    self.onStepFrame?(flags.contains(.shift) ? -5 : -1)
                    return nil
                case 124: // Right Arrow: ±1 frame, Shift+Right: ±5 frames (Premiere Pro standard)
                    self.onStepFrame?(flags.contains(.shift) ? 5 : 1)
                    return nil
                case 126: // Up Arrow: Previous Marker
                    self.onJumpMarker?(-1)
                    return nil
                case 125: // Down Arrow: Next Marker
                    self.onJumpMarker?(1)
                    return nil
                default:
                    break
                }

                guard flags.isEmpty else { return event }
                switch char {
                case "j":
                    self.onShuttleBackward?()
                    return nil
                case "k":
                    self.onPause?()
                    return nil
                case "l":
                    self.onShuttleForward?()
                    return nil
                case "i":
                    self.onSetRangeIn?()
                    return nil
                case "o":
                    self.onSetRangeOut?()
                    return nil
                case "=", "+":
                    self.onZoomIn?()
                    return nil
                case "-":
                    self.onZoomOut?()
                    return nil
                case "\\": // Premiere Pro: Zoom to Sequence (Fit 1x)
                    self.onZoomFit?()
                    return nil
                default:
                    return event
                }
            }
        }

        func remove() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        deinit { remove() }
    }
}

/// Premiere Pro Timeline Scroll-Wheel Handler: Option+Wheel zooms timeline, Wheel/Shift+Wheel steps frames when at 1x
struct TimelineWheelMonitor: NSViewRepresentable {
    let onOptionZoom: (Double) -> Void
    let onWheelStepFrames: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.hostView = view
        context.coordinator.onOptionZoom = onOptionZoom
        context.coordinator.onWheelStepFrames = onWheelStepFrames
        context.coordinator.installIfNeeded()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.hostView = nsView
        context.coordinator.onOptionZoom = onOptionZoom
        context.coordinator.onWheelStepFrames = onWheelStepFrames
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.remove()
    }

    final class Coordinator {
        weak var hostView: NSView?
        var onOptionZoom: ((Double) -> Void)?
        var onWheelStepFrames: ((Int) -> Void)?
        private var monitor: Any?

        func installIfNeeded() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let host = self.hostView, let window = host.window, event.window === window else {
                    return event
                }
                let localPt = host.convert(event.locationInWindow, from: nil)
                guard host.bounds.contains(localPt) else { return event }

                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                let dy = event.scrollingDeltaY
                guard abs(dy) > 0.1 else { return event }

                // Option + Scroll Wheel -> Premiere Pro Timeline Zoom!
                if flags.contains(.option) {
                    let factor = dy > 0 ? 1.18 : (1.0 / 1.18)
                    self.onOptionZoom?(factor)
                    return nil
                }

                // Shift + Scroll Wheel (or Command + Scroll Wheel) -> Frame stepping
                if flags.contains(.shift) || flags.contains(.command) {
                    let step = flags.contains(.shift) ? 5 : 1
                    self.onWheelStepFrames?(dy > 0 ? step : -step)
                    return nil
                }

                return event
            }
        }

        func remove() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        deinit { remove() }
    }
}
