import AppKit
import Carbon
import Common

// hbak fork: when this process (or the whole Mac) stalls, macOS queues the key presses and delivers them all at once
// afterwards. Playing every one of them back looked like an explosion of switches. Late switches are applied to the
// model only, and just the last one is shown.

/// Delivered later than this after the key went down: there may be more queued behind it.
private let lateHotkeyThreshold: TimeInterval = 0.08
/// Nobody presses two shortcuts this close together, these come out of the queue.
private let queuedHotkeyInterval: TimeInterval = 0.035
/// How long to let queued presses come in before showing the result.
private let backlogDrainDuration: Duration = .milliseconds(20)

@MainActor private var latestSwitchGeneration = 0
@MainActor private var lastHotkeyArrival: TimeInterval = 0
@MainActor private var lastHotkeyEventTime: TimeInterval? = nil
/// The model's focus is ahead of what has been shown: the next session has to focus even if its own command is a no-op.
@MainActor var isFocusSyncOwed = false

@MainActor
struct HotkeySwitch {
    private let generation: Int
    let isLate: Bool

    /// Must be called in the hotkey handler itself, before the next queued event is handled.
    init() {
        latestSwitchGeneration += 1
        generation = latestSwitchGeneration
        let now = ProcessInfo.processInfo.systemUptime
        let age = lastHotkeyEventTime.map { now - $0 } ?? 0
        lastHotkeyEventTime = nil
        let interval = now - lastHotkeyArrival
        lastHotkeyArrival = now
        isLate = age > lateHotkeyThreshold || interval < queuedHotkeyInterval
        hbakTrace("aero.hotkey age=\(Int(age * 1000))ms interval=\(Int(interval * 1000))ms late=\(isLate)")
    }

    /// Returns false if a newer switch came in, which will show the result instead.
    func waitForBacklog() async -> Bool {
        if !isLate { return true }
        isFocusSyncOwed = true
        try? await Task.sleep(for: backlogDrainDuration)
        return generation == latestSwitchGeneration
    }
}

/// Notes when each hotkey was pressed. Runs before HotKey's own handler, which doesn't pass the event on
/// (handlers on the same target are called newest first), so it has to be installed after the first hotkey.
@MainActor private var isHotkeyClockRunning = false
@MainActor func startHotkeyClock() {
    if isHotkeyClockRunning || isUnitTest { return }
    isHotkeyClockRunning = true
    var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    unsafe InstallEventHandler(GetEventDispatcherTarget(), { _, event, _ in
        let time = event.map { GetEventTime($0) }
        MainActor.assumeIsolated { lastHotkeyEventTime = time }
        return OSStatus(eventNotHandledErr)
    }, 1, &spec, nil, nil)
}

// MARK: - Activations that land late

/// Apps asked to come forward. Asked several times, an app can also land several times.
@MainActor private var requestedActivations: [pid_t: (at: ContinuousClock.Instant, hasLanded: Bool)] = [:]
@MainActor private var latestRequestedPid: pid_t? = nil
@MainActor private var lateActivationPid: pid_t? = nil

@MainActor func noteActivationRequested(_ pid: pid_t) {
    requestedActivations = requestedActivations.filter { ContinuousClock.now - $0.value.at < .seconds(2) }
    requestedActivations[pid] = (.now, false)
    latestRequestedPid = pid
    lateActivationPid = nil
}

@MainActor func noteActivated(_ pid: pid_t) {
    lateActivationPid = nil
    guard let requested = requestedActivations[pid] else { return }
    requestedActivations[pid]?.hasLanded = true
    // Once it has landed, coming forward again soon becomes more likely to be the user's doing (Cmd-Tab)
    let window: Duration = requested.hasLanded ? .milliseconds(600) : .seconds(2)
    if pid != latestRequestedPid, ContinuousClock.now - requested.at < window { lateActivationPid = pid }
}

/// The user clicked: whatever comes forward now is their choice.
@MainActor func noteMouseDown() { requestedActivations = [:] }

/// True (once) if `pid` is in front only because an earlier switch's activation landed after a newer switch.
@MainActor func consumeLateActivation(_ pid: pid_t) -> Bool {
    if lateActivationPid != pid { return false }
    lateActivationPid = nil
    return true
}

// MARK: - Tracing (only while /tmp/bartrace/on exists)

func hbakTrace(_ text: @autoclosure () -> String) {
    guard access("/tmp/bartrace/on", F_OK) == 0 else { return }
    let line = String(format: "%.6f %@\n", Date().timeIntervalSince1970, text())
    let fd = open("/tmp/bartrace/events.log", O_WRONLY | O_APPEND | O_CREAT, 0o644)
    guard fd >= 0 else { return }
    _ = line.withCString { write(fd, $0, strlen($0)) }
    close(fd)
}

/// Logs when the main thread doesn't respond, with a `sample` of what it was doing.
func startStallMonitor() {
    let thread = Thread {
        var lastSample = Date.distantPast
        while true {
            Thread.sleep(forTimeInterval: 0.1)
            if access("/tmp/bartrace/on", F_OK) != 0 { Thread.sleep(forTimeInterval: 2); continue }
            let responded = DispatchSemaphore(value: 0)
            let start = DispatchTime.now()
            DispatchQueue.main.async { responded.signal() }
            if responded.wait(timeout: start + 0.12) == .success { continue }
            if Date().timeIntervalSince(lastSample) > 20 {
                lastSample = Date()
                let process = Process()
                process.executableURL = URL(filePath: "/usr/bin/sample")
                process.arguments = [String(getpid()), "1", "5", "-file", "/tmp/bartrace/stall-\(Int(Date().timeIntervalSince1970)).txt"]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                try? process.run()
            }
            responded.wait()
            let ms = (DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
            hbakTrace("aero.stall main thread blocked for \(ms)ms")
        }
    }
    thread.name = "hbak stall monitor"
    thread.start()
}
