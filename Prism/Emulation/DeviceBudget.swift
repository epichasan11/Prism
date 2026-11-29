//
//  DeviceBudget.swift
//  Prism
//
//  What this phone or iPad can actually afford. The emulation core owns nearly
//  all of the cost of a big title, so the host has only three real levers:
//
//    * refuse a launch that iOS would jetsam-kill before the guest allocates,
//    * cap the internal resolution multiplier to the memory it has,
//    * hold 60 fps and only drop to 30 when iOS is already cutting the chip
//      hard (Low Power Mode or a critical thermal state).
//
//  A 4 GB iPhone cannot run a 4 GB Switch guest no matter what the front end
//  does; the honest behaviour is to say so up front instead of dying mid-boot.
//

import Foundation

struct DeviceBudget {
    enum LaunchVerdict {
        /// Enough headroom for the guest and the host's own buffers.
        case fits
        /// It may start, but iOS is likely to throttle it or kill it later.
        case tight(String)
        /// The guest cannot possibly fit; refuse before it allocates.
        case impossible(String)
    }

    /// Bytes this process may still allocate before iOS kills it.
    let availableMemory: UInt64
    let thermalState: ProcessInfo.ThermalState
    let lowPowerModeEnabled: Bool

    private static let mb: UInt64 = 1024 * 1024

    /// `os_proc_available_memory()` reports 0 where no jetsam limit applies —
    /// the Simulator, and briefly while the process is still starting up. Read
    /// as "zero bytes free" that would refuse every launch and pin the
    /// resolution to 1x, so an unmeasured device is treated as unconstrained.
    private var memoryIsKnown: Bool { availableMemory > 0 }

    static func current() -> DeviceBudget {
        DeviceBudget(availableMemory: UInt64(max(0, JITDiagnostics.availableMemoryBytes())),
                     thermalState: ProcessInfo.processInfo.thermalState,
                     lowPowerModeEnabled: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    // MARK: - Pacing

    /// Frame rate the host paces at. Halving it halves the per-second CPU and
    /// GPU work, which turns "hot phone at 22 fps" into "warm phone at a steady
    /// 30" for the same frame budget.
    var frameRate: Double {
        // 60 fps is the target the whole pipeline is built around. Only the two
        // states where iOS is already throttling the SoC hard drop the pace to
        // 30; a merely warm chassis keeps 60 and the HUD shows the real rate.
        if lowPowerModeEnabled || thermalState == .critical {
            return 30
        }
        return 60
    }

    var isThrottled: Bool { frameRate < 60 }

    /// Highest internal resolution multiplier worth offering. Each step is 4x
    /// the pixels; 3x on a phone is 9x the fill rate of native, which no iPhone
    /// sustains for a large title.
    var maximumResolutionScale: Int {
        if lowPowerModeEnabled { return 1 }
        guard memoryIsKnown else { return 4 }
        if availableMemory < 768 * Self.mb { return 1 }
        if availableMemory < 1536 * Self.mb { return 2 }
        return 4
    }

    // MARK: - Launch gate

    // MARK: - Guest memory pool

    /// UserDefaults key holding the Switch guest pool size in gigabytes.
    /// 0 means "let the core decide".
    static let switchPoolDefaultsKey = "prism.switchGuestPoolGB"

    static func switchPoolBytes(gigabytes: Int) -> UInt64 {
        guard gigabytes > 0 else { return 0 }
        return UInt64(gigabytes) * 1024 * mb
    }

    /// What the guest itself needs, and what it needs to run well.
    /// 3DS emulation wants 128 MB of FCRAM plus a few hundred MB of caches; a
    /// Switch core reserves its guest pool up front, so its requirement is that
    /// pool plus shader/code caches and the host's own buffers.
    static func guestFootprint(for platform: GamePlatform,
                               switchPoolBytes: UInt64 = 0) -> (minimum: UInt64, comfortable: UInt64) {
        switch platform {
        case .nintendo3DS:
            return (384 * mb, 768 * mb)
        case .nintendoSwitch:
            // No explicit pool: assume the core's full retail-sized guest.
            guard switchPoolBytes > 0 else { return (3584 * mb, 4608 * mb) }
            return (switchPoolBytes + 512 * mb, switchPoolBytes + 1024 * mb)
        case .nintendoDS:
            // 4 MB of main RAM plus the software renderer's framebuffers and
            // the core's own tables; DS is the lightest of the three by far.
            return (128 * mb, 256 * mb)
        }
    }

    /// One sentence for Settings: what the chosen pool demands on this device.
    /// Shrinking the pool is not a trick that makes a heavy title fit — it only
    /// lets titles that never touch the rest of guest RAM boot at all.
    static func switchPoolNote(poolBytes: UInt64, availableMemory: UInt64) -> String {
        let need = formatted(guestFootprint(for: .nintendoSwitch, switchPoolBytes: poolBytes).minimum)
        guard poolBytes > 0 else {
            return "Default pool: asks for about \(need) free at launch, so heavy Switch titles stay out of reach on a 4 GB phone."
        }
        let have = availableMemory > 0
            ? "\(formatted(availableMemory)) is free now"
            : "free memory is not measurable right now"
        return "A \(formatted(poolBytes)) pool wants about \(need) free, and \(have). This only helps titles that never use the rest: anything needing more guest RAM than the pool fails to boot."
    }

    func verdict(for platform: GamePlatform, switchPoolBytes: UInt64 = 0) -> LaunchVerdict {
        // Nothing to compare against: let the core try rather than refuse on a
        // number the OS declined to give us.
        guard memoryIsKnown else { return .fits }

        let footprint = Self.guestFootprint(for: platform, switchPoolBytes: switchPoolBytes)
        let free = Self.formatted(availableMemory)

        if availableMemory < footprint.minimum {
            return .impossible("\(platform.displayName) emulation needs roughly \(Self.formatted(footprint.minimum)) of free memory and only \(free) is available, so iOS would kill Prism during boot. Close other apps and try again, or use a device with more RAM.")
        }
        if availableMemory < footprint.comfortable {
            return .tight("Only \(free) free — \(platform.displayName) emulation wants about \(Self.formatted(footprint.comfortable))")
        }
        return .fits
    }

    static func formatted(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)
    }
}
