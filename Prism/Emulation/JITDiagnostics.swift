//
//  JITDiagnostics.swift
//  Prism
//
//  iOS never grants an app writable+executable memory unless the process is
//  being debugged by a process that holds the debugger entitlement. That is the
//  mechanism every sideload JIT enabler uses: attach a debugger (StikDebug, a
//  SideStore/AltStore debug build, Xcode, JITStreamer) and the kernel sets
//  CS_DEBUGGED on your process, at which point the W^X gate opens.
//
//  Detection strategy, cheapest and most reliable first:
//    1. csops(CS_OPS_STATUS) -> CS_DEBUGGED. Authoritative for "a debugger is
//       attached", which is exactly what unlocks JIT.
//    2. A real allocation test: mmap a page, then mprotect it to RX. A debugged
//       process may do that on ordinary anonymous memory; MAP_JIT is only a
//       second attempt, because on iOS it needs dynamic-codesigning and is
//       refused for a merely debugged process. Requiring MAP_JIT (as an older
//       build of this probe did) reports "no JIT" even while StikDebug is
//       attached.
//    3. os_proc_available_memory() to decide whether the title can even fit,
//       independent of JIT.
//
//  csops is a private symbol, so it is resolved with dlsym instead of being
//  linked: the app still builds and runs if the symbol ever disappears.
//

import Darwin
import Foundation

// libSystem exports os_proc_available_memory() since iOS 13; declaring it here
// keeps the call available regardless of which SDK headers expose it.
@_silgen_name("os_proc_available_memory")
private func prism_os_proc_available_memory() -> Int

struct JITStatus {
    enum Verdict: String {
        case enabled
        case disabled
        case unknown
    }

    let verdict: Verdict
    let debuggerAttached: Bool
    let executableMappingWorked: Bool
    let availableMemory: Int
    let detail: String

    var isAvailable: Bool { verdict == .enabled }

    var shortLabel: String {
        switch verdict {
        case .enabled: return "Enabled"
        case .disabled: return "Interpreter"
        case .unknown: return "Unknown"
        }
    }

    var formattedAvailableMemory: String {
        ByteCountFormatter.string(fromByteCount: Int64(availableMemory), countStyle: .memory)
    }
}

enum JITDiagnostics {
    private typealias CsopsFunction =
        @convention(c) (pid_t, UInt32, UnsafeMutableRawPointer?, Int) -> Int32

    private static let csOpsStatus: UInt32 = 0
    private static let csDebugged: UInt32 = 0x1000_0000
    private static let mapJIT: Int32 = 0x0800

    private static let csops: CsopsFunction? = {
        guard let handle = dlopen("/usr/lib/libSystem.B.dylib", RTLD_NOW) else { return nil }
        guard let symbol = dlsym(handle, "csops") else { return nil }
        return unsafeBitCast(symbol, to: CsopsFunction.self)
    }()

    static func evaluate() -> JITStatus {
        let debugged = debuggerAttached()
        let executable = executableMappingWorks()
        let memory = availableMemoryBytes()

        let verdict: JITStatus.Verdict
        let detail: String

        if debugged && executable {
            verdict = .enabled
            detail = "Debugger-attached code cache available. Cores can JIT at full speed."
        } else if debugged && !executable {
            verdict = .unknown
            detail = "A debugger is attached but the RX mapping was refused. Dynarmic may still fail; the interpreter fallback is used."
        } else if executable {
            verdict = .enabled
            detail = "Executable memory mapping succeeded even without CS_DEBUGGED (unsigned/JIT-enabled install)."
        } else if csops == nil {
            verdict = .unknown
            detail = "csops is unavailable on this OS build; assuming no JIT and using the interpreter."
        } else {
            verdict = .disabled
            detail = "No writable code cache. Prism runs 3DS cores in interpreter mode and cannot start Switch titles. Relaunch through a debugger-based JIT enabler to enable it."
        }

        return JITStatus(verdict: verdict,
                         debuggerAttached: debugged,
                         executableMappingWorked: executable,
                         availableMemory: memory,
                         detail: detail)
    }

    // MARK: - Probes

    /// Bytes this process may still allocate before iOS kills it.
    static func availableMemoryBytes() -> Int {
        max(0, prism_os_proc_available_memory())
    }

    static func debuggerAttached() -> Bool {
        guard let function = JITDiagnostics.csops else { return false }
        var flags: UInt32 = 0
        let result = function(getpid(), csOpsStatus, &flags, MemoryLayout<UInt32>.size)
        guard result == 0 else { return false }
        return (flags & csDebugged) != 0
    }

    /// The debugger route grants RX by flipping ordinary anonymous memory. The
    /// MAP_JIT route needs `dynamic-codesigning` (TrollStore) and is tried as a
    /// fallback so both kinds of install are covered.
    static func executableMappingWorks() -> Bool {
        mappingWorks(useMapJIT: false) || mappingWorks(useMapJIT: true)
    }

    private static func mappingWorks(useMapJIT: Bool) -> Bool {
        let pageSize = Int(getpagesize())
        let length = pageSize * 2
        var flags = MAP_PRIVATE | MAP_ANON
        if useMapJIT { flags |= mapJIT }

        guard let pointer = mmap(nil, length, PROT_READ | PROT_WRITE, flags, -1, 0),
              pointer != MAP_FAILED else {
            return false
        }
        defer { munmap(pointer, length) }

        // A JIT code cache only helps if the page may be flipped to executable.
        return mprotect(pointer, pageSize, PROT_READ | PROT_EXEC) == 0
    }
}

/// Settings switch "Use JIT when available". Defaults to true, so a working
/// code cache is used without any configuration. Turning it off forces the
/// interpreter and is the escape hatch for a build that crashes inside the JIT.
/// It only ever subtracts: the probe above still has to find a code cache.
enum JITPreferences {
    static let enabledDefaultsKey = "prism.useJIT"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledDefaultsKey) as? Bool ?? true
    }
}

extension JITStatus {
    /// Applies the "Use JIT when available" switch to a probe result. The switch
    /// can only subtract: without a code cache the probe already says .disabled,
    /// so a missing JIT is never turned into a claimed one.
    func respectingUserSwitch(_ enabled: Bool) -> JITStatus {
        guard isAvailable, !enabled else { return self }
        return JITStatus(verdict: .disabled,
                         debuggerAttached: debuggerAttached,
                         executableMappingWorked: executableMappingWorked,
                         availableMemory: availableMemory,
                         detail: "JIT is available but turned off in Settings. Prism runs the fast interpreter.")
    }
}
