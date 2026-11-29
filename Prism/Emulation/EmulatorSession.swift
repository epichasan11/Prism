//
//  EmulatorSession.swift
//  Prism
//
//  Owns one PRISMEmulatorCore and the dedicated emulation thread.
//
//  Threading contract:
//    * load / step / shutdown happen on `queue` (serial, userInteractive).
//    * @Published state is only mutated on the main queue.
//    * Input is read as a value snapshot from InputRouter once per frame.
//

import Combine
import Darwin
import Foundation
import Metal
import QuartzCore
import UIKit

enum EmulatorPresentationMode {
    case layer
    case cpuFramebuffer
}

final class EmulatorSession: ObservableObject {
    enum Status: Equatable {
        case idle
        case loading
        case running
        case paused
        case failed(String)
        case coreUnavailable
    }

    let game: GameTitle
    let jit: JITStatus
    /// Guest RAM the core was told to reserve; 0 = the core's own default.
    let switchPoolBytes: UInt64
    let presentationMode: EmulatorPresentationMode
    let presenter: MetalPresenter?

    @Published private(set) var status: Status = .idle
    @Published private(set) var fps: Double = 0
    @Published private(set) var logTail: String = ""
    /// One line of thermal / memory advice, shown while a game is running.
    @Published private(set) var budgetNotice: String?
    /// Same number as `frameRate`, but observable, so the MTKView can follow a
    /// mid-session downgrade to 30 fps. Presentation and pacing have to agree;
    /// a view that keeps waking at 60 Hz while the core produces 30 makes an
    /// evenly paced stream look like it stutters.
    @Published private(set) var hostFrameRate: Double = 60

    private let core: PRISMEmulatorCore
    private let queue = DispatchQueue(label: "com.prism.emulation", qos: .userInteractive)
    private let stateLock = NSLock()
    private weak var attachedLayer: CAMetalLayer?
    private var shouldStop = false
    private var isPaused = false
    private var startedAt = CACurrentMediaTime()
    private var logLines: [String] = []
    /// Guarded by stateLock: the run loop reads it every frame.
    private var frameRateValue: Double = 60
    private var launchNotes: [String] = []
    private var observers: [NSObjectProtocol] = []

    init(game: GameTitle) {
        self.game = game

        // The probe says what the device allows; the Settings switch is the
        // escape hatch. Both collapse into one verdict here, so the banner, the
        // adapter and the Settings row can never disagree.
        let jitStatus = JITDiagnostics.evaluate().respectingUserSwitch(JITPreferences.isEnabled)
        self.jit = jitStatus

        let budget = DeviceBudget.current()
        frameRateValue = budget.frameRate

        let core = PRISMEmulatorCore(platform: game.platform.bridgeValue)
        self.core = core
        core.jitEnabled = jitStatus.isAvailable

        // How much guest RAM a Switch core should reserve up front. 0 leaves the
        // core's own default in place; a smaller pool is the only way a light
        // title can boot on a 4 GB phone, and the launch gate below follows it.
        let poolBytes = game.platform == .nintendoSwitch
            ? DeviceBudget.switchPoolBytes(
                gigabytes: UserDefaults.standard.integer(forKey: DeviceBudget.switchPoolDefaultsKey))
            : 0
        self.switchPoolBytes = poolBytes
        core.guestMemoryPoolBytes = poolBytes

        let storedScale = max(1, min(4, UserDefaults.standard.integer(forKey: "prism.resolutionScale")))
        let affordableScale = min(storedScale, budget.maximumResolutionScale)
        core.resolutionScale = Int32(affordableScale)
        // Kept out of launchNotes until every stored property is initialised.
        let scaleNote = affordableScale < storedScale
            ? "resolution capped at \(affordableScale)x on this device"
            : nil

        if core.presentationMode == PRISMPresentationModeLayer {
            presentationMode = .layer
            presenter = nil
        } else {
            let framePresenter = MetalPresenter()
            presentationMode = .cpuFramebuffer
            presenter = framePresenter
            core.cpuFrameHandler = { [weak framePresenter] bytes, width, height, stride in
                guard let framePresenter = framePresenter else { return }
                framePresenter.submit(rgba: bytes,
                                      width: Int(width),
                                      height: Int(height),
                                      bytesPerRow: Int(stride))
            }
        }

        core.logHandler = { [weak self] line in
            guard let self = self else { return }
            DispatchQueue.main.async { self.appendLog(line) }
        }

        // One session at a time, so per-session observers are fine; they are
        // removed in -deinit instead of piling up per game.
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification,
                               object: nil,
                               queue: .main) { [weak self] _ in
                self?.refreshBudget()
            },
            center.addObserver(forName: .NSProcessInfoPowerStateDidChange,
                               object: nil,
                               queue: .main) { [weak self] _ in
                self?.refreshBudget()
            },
            center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                               object: nil,
                               queue: .main) { [weak self] _ in
                self?.handleMemoryWarning()
            }
        ]

        launchNotes = scaleNote.map { [$0] } ?? []
        if poolBytes > 0 && poolBytes < 3 * 1024 * 1024 * 1024 {
            launchNotes.append("Switch guest pool limited to \(DeviceBudget.formatted(poolBytes)) — titles that need more will fail to boot")
        }

        if !core.isAvailable {
            status = .coreUnavailable
        }
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        // A view can go away without -onDisappear (navigation stack rebuild,
        // app termination). Stop the loop and shut the core down on its own
        // queue, so no guest thread outlives the session and keeps a core hot.
        stateLock.lock()
        shouldStop = true
        stateLock.unlock()
        let core = self.core
        queue.async {
            core.setPaused(true)
            core.shutdown()
        }
    }

    var coreName: String { core.coreName }

    /// Seconds of play time accumulated for this session (library statistics).
    var playDuration: TimeInterval {
        guard startedAt > 0 else { return 0 }
        return max(0, CACurrentMediaTime() - startedAt)
    }

    /// Frames per second the host paces at: 60, or 30 under Low Power Mode or a
    /// critical thermal state. The run loop reads this under `stateLock`;
    /// SwiftUI observes `hostFrameRate` for the same value, so the view and the
    /// pacing cannot disagree.
    var frameRate: Double {
        stateLock.lock()
        defer { stateLock.unlock() }
        return frameRateValue
    }

    // MARK: - Lifecycle (main thread)

    func start() {
        guard status == .idle || status == .coreUnavailable else { return }
        guard core.isAvailable else {
            status = .coreUnavailable
            return
        }
        // Cores with no interpreter fallback (Switch) cannot start without a
        // writable code cache. Fail before allocating a guest, not mid-boot.
        if core.requiresJIT && !jit.isAvailable {
            status = .failed("\(core.coreName) needs JIT for this title, and this build has none. Relaunch Prism through a debugger-based JIT enabler and try again.")
            return
        }

        // Refuse a launch the device cannot hold rather than be killed by
        // jetsam halfway through the guest's boot.
        let budget = DeviceBudget.current()
        hostFrameRate = budget.frameRate
        switch budget.verdict(for: game.platform, switchPoolBytes: switchPoolBytes) {
        case .impossible(let reason):
            status = .failed(reason)
            return
        case .tight(let note):
            launchNotes.append(note)
            updateBudgetNotice(budget)
        case .fits:
            break
        }

        status = .loading
        startedAt = CACurrentMediaTime()
        stateLock.lock()
        shouldStop = false
        isPaused = false
        stateLock.unlock()

        let romURL = game.romURL
        let keysURL = AppPaths.keys
        let userURL = game.saveDirectory
        try? FileManager.default.createDirectory(at: userURL, withIntermediateDirectories: true)

        queue.async { [weak self] in
            guard let self = self else { return }
            do {
                try self.core.loadROM(at: romURL, keysDirectory: keysURL, userDirectory: userURL)
                self.publish { self.status = .running }
                self.runLoop()
            } catch {
                let text = error.localizedDescription
                self.publish { self.status = .failed(text) }
            }
        }
    }

    func stop() {
        stateLock.lock()
        let alreadyStopped = shouldStop
        shouldStop = true
        stateLock.unlock()
        guard !alreadyStopped else { return }

        // Queued behind the run loop, so the core is never shut down mid-frame.
        queue.async { [weak self] in
            guard let self = self else { return }
            self.core.setPaused(true)
            self.core.shutdown()
        }
    }

    func togglePause() {
        stateLock.lock()
        isPaused.toggle()
        let paused = isPaused
        stateLock.unlock()

        // Hop to the emulation queue: the run loop checks isPaused before every
        // frame, so pausing here still takes effect immediately, but the core is
        // never asked to pause from the main thread while it is mid-frame.
        queue.async { [weak self] in
            self?.core.setPaused(paused)
        }
        // A drag in progress when the panel disappears never delivers onEnded,
        // so pause is the second place the bottom-screen contact is dropped.
        if paused { InputRouter.shared.clearOverlayTouch() }
        publish { self.status = paused ? .paused : .running }
    }

    /// Main thread. Called when the app leaves the foreground: letting the
    /// emulation thread spin while iOS suspends the process is how a session
    /// ends up jetsam-killed or stuck on resume.
    func pauseForBackground() {
        guard status == .running else { return }
        togglePause()
    }

    func resumeIfPaused() {
        stateLock.lock()
        let paused = isPaused
        stateLock.unlock()
        if paused { togglePause() }
    }

    func restart() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.core.reset()
        }
    }

    // MARK: - Surface

    func attach(layer: CAMetalLayer, size: CGSize) {
        guard presentationMode == .layer else { return }
        let scale = max(1, UIScreen.main.scale)

        // layoutSubviews calls this repeatedly; only the first call does real work.
        if attachedLayer === layer {
            core.updateDrawableSize(CGSize(width: max(1, size.width * scale),
                                           height: max(1, size.height * scale)))
            return
        }

        guard let device = MTLCreateSystemDefaultDevice(),
              let commandQueue = device.makeCommandQueue() else {
            // No Metal means no surface: say so instead of showing a black view
            // that still claims the game is running.
            status = .failed("Metal is not available on this device, so the \(core.coreName) surface cannot be created.")
            return
        }

        attachedLayer = layer
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        layer.contentsScale = scale
        layer.allowsNextDrawableTimeout = false

        let drawableSize = CGSize(width: max(1, size.width * scale),
                                  height: max(1, size.height * scale))
        layer.drawableSize = drawableSize
        core.attach(layer, device: device, commandQueue: commandQueue, drawableSize: drawableSize)
    }

    // MARK: - Emulation loop (background)

    private func runLoop() {
        var nextFrame = CACurrentMediaTime()
        var framesSinceSample = 0
        var sampleStart = CACurrentMediaTime()

        while true {
            stateLock.lock()
            let stop = shouldStop
            let paused = isPaused
            let fps = frameRateValue
            stateLock.unlock()

            if stop { break }
            if paused {
                Thread.sleep(forTimeInterval: 0.02)
                nextFrame = CACurrentMediaTime()
                continue
            }

            // Re-read every frame so a thermal downgrade applies immediately.
            let frameInterval = 1.0 / max(1, fps)

            let now = CACurrentMediaTime()
            if now < nextFrame {
                // Sleep straight to an absolute deadline: one wake-up per frame
                // instead of re-checking every 8 ms, which is the cheap end of
                // battery life on a throttled phone. Thread.sleep rounds every
                // single frame up, and that rounding is what makes an evenly
                // paced stream feel uneven at 60 Hz.
                PrismPacing.wait(until: nextFrame)
                continue
            }

            core.setPadState(InputRouter.shared.mergedPadState())

            do {
                try core.stepFrame()
            } catch {
                let text = error.localizedDescription
                publish { self.status = .failed(text) }
                break
            }

            framesSinceSample += 1
            nextFrame += frameInterval
            if nextFrame < now - frameInterval * 4 {
                // Recover from a long stall instead of burning through frames.
                nextFrame = now
            }

            if now - sampleStart >= 0.5 {
                let measured = Double(framesSinceSample) / (now - sampleStart)
                framesSinceSample = 0
                sampleStart = now
                publish { self.fps = measured }
            }
        }
    }

    // MARK: - Budget

    private func refreshBudget() {
        let budget = DeviceBudget.current()
        stateLock.lock()
        frameRateValue = budget.frameRate
        stateLock.unlock()
        hostFrameRate = budget.frameRate
        updateBudgetNotice(budget)
    }

    /// Main thread only. Launch notes and the thermal state collapse into one
    /// line so the HUD never grows past a single capsule.
    private func updateBudgetNotice(_ budget: DeviceBudget) {
        var parts = launchNotes
        if budget.isThrottled {
            let cause = budget.lowPowerModeEnabled ? "Low Power Mode" : "device is too hot"
            parts.insert("pacing at \(Int(budget.frameRate)) fps — \(cause)", at: 0)
        }
        budgetNotice = parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// iOS is about to kill something. Hand back the frame buffer first; the
    /// guest's own allocations are the core's business, not ours.
    private func handleMemoryWarning() {
        presenter?.trim()
        if logLines.count > 8 {
            logLines.removeFirst(logLines.count - 8)
        }
        appendLog("Memory warning: released the frame buffer.")
    }

    // MARK: - Helpers

    private func publish(_ block: @escaping () -> Void) {
        DispatchQueue.main.async(execute: block)
    }

    private func appendLog(_ line: String) {
        logLines.append(line)
        if logLines.count > 40 { logLines.removeFirst(logLines.count - 40) }
        logTail = logLines.suffix(6).joined(separator: "\n")
    }
}

/// Deadline-accurate sleeping for the emulation loop.
///
/// `Thread.sleep(forTimeInterval:)` rounds every frame up to the next
/// scheduling opportunity, so a 16.67 ms budget silently becomes ~17.5 ms and
/// the average frame rate sags below the target with visible jitter.
/// `mach_wait_until` sleeps until an absolute instant and returns as soon as it
/// is reached, which is what keeps a paced stream evenly spaced.
private enum PrismPacing {
    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        // The return value says nothing we can act on; binding it keeps the
        // build free of an unused-result warning.
        _ = mach_timebase_info(&info)
        return info
    }()

    /// Nanoseconds per mach tick: 1.0 on arm64, 125/3 on Intel. A timebase call
    /// that fails leaves the struct zeroed, and dividing by that would make the
    /// deadline NaN — which then traps in the UInt64 cast — so it falls back to
    /// 1.0 instead of trusting the struct.
    private static let nanosecondsPerTick: Double = {
        let numerator = Double(timebase.numer)
        let denominator = Double(timebase.denom)
        guard numerator > 0, denominator > 0 else { return 1 }
        return numerator / denominator
    }()

    private static func ticks(forSeconds seconds: TimeInterval) -> UInt64 {
        guard seconds > 0, seconds.isFinite else { return 0 }
        let ticks = (seconds * 1_000_000_000 / nanosecondsPerTick).rounded()
        // `UInt64(_: Double)` traps on NaN, on infinity and on overflow, and this
        // runs on the emulation thread, so the value is clamped before casting.
        guard ticks.isFinite, ticks > 0 else { return 0 }
        return UInt64(min(ticks, Double(UInt64.max / 2)))
    }

    static func wait(until deadline: CFTimeInterval) {
        let remaining = deadline - CACurrentMediaTime()
        guard remaining > 0 else { return }
        // mach_wait_until returns kern_return_t; the value is not interesting
        // here, so it is bound explicitly rather than left dangling.
        _ = mach_wait_until(mach_absolute_time() + ticks(forSeconds: remaining))
    }
}
