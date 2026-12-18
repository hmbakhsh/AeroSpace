import AppKit
import Common

@MainActor
private var activeRefreshTask: Task<(), any Error>? = nil

@MainActor
func scheduleCancellableCompleteRefreshSession(
    _ event: RefreshSessionEvent,
    optimisticallyPreLayoutWorkspaces: Bool = false,
) {
    activeRefreshTask?.cancel()
    let prev = activeRefreshTask
    activeRefreshTask = Task.startUnstructured { @MainActor in
        _ = await prev?.result
        try checkCancellation(.cancellable)
        // hbak fork: a complete refresh queries every app. Right after a switch that competes with the new window being
        // moved in and activated, and with the next switch. Each switch cancels this and starts the wait over.
        while let wait = timeUntilSwitchSettled() {
            try await Task.sleep(for: wait)
        }
        await runHeavyCompleteRefreshSession(
            event,
            assumeCancellable: true,
            optimisticallyPreLayoutWorkspaces: optimisticallyPreLayoutWorkspaces,
        )
    }
}

@MainActor
private func timeUntilSwitchSettled() -> Duration? {
    guard !isUnitTest, let lastAeroSpaceNativeFocusRequest else { return nil }
    let wait = .milliseconds(200) - (ContinuousClock.now - lastAeroSpaceNativeFocusRequest)
    return wait > .zero ? wait : nil
}

@MainActor
func runHeavyCompleteRefreshSession(
    _ event: RefreshSessionEvent,
    assumeCancellable: Bool,
    layoutWorkspaces shouldLayoutWorkspaces: Bool = true,
    optimisticallyPreLayoutWorkspaces: Bool = false,
) async {
    let state = signposter.beginInterval(#function, "event: \(event) axTaskLocalAppThreadToken: \(axTaskLocalAppThreadToken?.idForDebug)")
    defer { signposter.endInterval(#function, state) }
    if !TrayMenuModel.shared.isEnabled { return }
    hbakTrace("aero.heavy start \(event)")
    defer { hbakTrace("aero.heavy end \(event)") }
    let res = await Result {
        try await $refreshSessionEvent.withValue(event) {
            let nativeFocused = try await getNativeFocusedWindow(.cancellable)
            if let nativeFocused { try await debugWindowsIfRecording(nativeFocused, .cancellable) }
            updateFocusCache(nativeFocused)

            if shouldLayoutWorkspaces && optimisticallyPreLayoutWorkspaces { try await layoutWorkspaces() }

            await refreshModel_nonCancellable()
            try await refresh()
            gcMonitors()

            scheduleTrayTextUpdate()
            SecureInputPanel.shared.refresh()
            closeWorkspaceSlotGaps()
            try await normalizeLayoutReason()
            broadcastWindowsChangedIfNeeded()
            if shouldLayoutWorkspaces { try await layoutWorkspaces() }
        }
    }
    switch res {
        case .success(()): break
        case .failure(let err as CancellationError): check(assumeCancellable, "Non cancellable refresh session was canceled: \(err) (\(type(of: err)))")
        case .failure(let err): die("Illegal error: \(err)")
    }
}

@MainActor
func runLightSession<T>(
    _ event: RefreshSessionEvent,
    _: RunSessionGuard,
    syncNativeFocus: Bool = true,
    shouldShow: @MainActor () async -> Bool = { true },
    body: @MainActor () async throws -> T,
) async throws -> T {
    let state = signposter.beginInterval(#function, "event: \(event) axTaskLocalAppThreadToken: \(axTaskLocalAppThreadToken?.idForDebug)")
    defer { signposter.endInterval(#function, state) }
    activeRefreshTask?.cancel() // Give priority to runSession
    return try await $refreshSessionEvent.withValue(event) {
        if syncNativeFocus {
            let nativeFocused = try await getNativeFocusedWindow(.cancellable)
            if let nativeFocused { try await debugWindowsIfRecording(nativeFocused, .cancellable) }
            updateFocusCache(nativeFocused)
        }
        let focusBefore = globalFocus.windowOrNil

        // Not while working off a backlog: this announces focus changes that are never shown
        if !isFocusSyncOwed { await refreshModel_nonCancellable() }
        let result = try await body()
        if await !shouldShow() { return result }
        closeWorkspaceSlotGaps()
        await refreshModel_nonCancellable()

        let focusAfter = globalFocus.windowOrNil
        let isFocusOwed = isFocusSyncOwed
        isFocusSyncOwed = false

        scheduleTrayTextUpdate()
        SecureInputPanel.shared.refresh()
        broadcastWindowsChangedIfNeeded()
        // hbak fork: focus as soon as the tiled windows are on their way. Everything after that waits for answers
        // from apps, and a busy one used to hold up the switch.
        let syncFocusToMacOs: @MainActor () -> () = {
            // A newer session may have moved on while this one was waiting for an app
            if focusBefore != focusAfter || isFocusOwed, focusAfter == globalFocus.windowOrNil { focusAfter?.nativeFocus() }
        }
        if event.isFocusFollowsMouse {
            syncFocusToMacOs()
        } else {
            try await layoutWorkspaces(afterTiling: syncFocusToMacOs)
        }
        if !event.isFocusFollowsMouse { scheduleCancellableCompleteRefreshSession(event) }
        return result
    }
}

enum RunSessionGuard: Sendable {
    case forceRun

    @MainActor
    static var isServerEnabled: Self? { TrayMenuModel.shared.isEnabled ? forceRun : nil }
    @MainActor
    static func isServerEnabled(orIsEnableCommand command: (any Command)?) -> Self? {
        command is EnableCommand ? .forceRun : .isServerEnabled
    }
    @MainActor
    static func checkServerIsEnabledOrDie(fileId: MyFileId = #myFileId) -> Self {
        .isServerEnabled ?? dieT("server is disabled", fileId: fileId)
    }
}

@MainActor
func refreshModel_nonCancellable() async {
    if refreshSessionEvent?.isFocusFollowsMouse == true {
        await checkOnFocusChangedCallbacks_nonCancellable()
    } else {
        Workspace.garbageCollectUnusedWorkspaces()
        Workspace.forceAssignWorkspaces()
        await checkOnFocusChangedCallbacks_nonCancellable()
        normalizeContainers()
    }
}

@MainActor
private func refresh() async throws {
    // Garbage collect terminated apps and windows before working with all windows
    let mapping: [MacApp: ResOrTimeout<[OpaqueWindowId: WindowLifeStatus]>] = try await MacApp
        .refreshAllAndGetAliveWindowIds(frontmostAppBundleId: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    let aliveWindowIds = mapping.values.compactMap(\.valueOrNilIfTimeout).flatMap(\.keys).toSet()
    let timedOutApps = mapping.filter { $0.value == .timeout }.keys.toSet()

    for window in MacWindow.allWindows {
        if !aliveWindowIds.contains(window.windowId) && !timedOutApps.contains(window.macApp) {
            window.lifeStatus = .dead
            window.garbageCollect(skipClosedWindowsCache: false)
        }
    }
    for (app, windows) in mapping {
        for (windowId, lifeStatus) in windows.valueOrNilIfTimeout ?? [:] {
            try await MacWindow.getOrRegister(windowId: windowId, macApp: app)?.lifeStatus = lifeStatus
        }
    }

    // Garbage collect workspaces after apps, because workspaces contain apps.
    Workspace.garbageCollectUnusedWorkspaces()
}

func refreshObs(_: AXObserver, _ ax: AXUIElement, notif: CFString, _: UnsafeMutableRawPointer?) {
    let notif = notif as String
    var pid: pid_t = 0
    let gotPid = unsafe AXUIElementGetPid(ax, &pid) == .success
    let isWindowCreated = notif == kAXWindowCreatedNotification && gotPid
    hbakTrace("aero.ax \(notif) pid=\(pid)")
    Task.startUnstructured { @MainActor in
        if !TrayMenuModel.shared.isEnabled { return }
        if isWindowCreated { await detectNewWindows(pid: pid) }
        scheduleCancellableCompleteRefreshSession(.ax(notif))
    }
}

/// hbak fork: a new window used to wait for a complete refresh, which asks every app for its windows and is cancelled
/// and restarted by each of the notifications a launching app sends (~0.5 s for a new app's first window, visible on
/// the wrong workspace meanwhile). Ask only the app that created it, right away.
@MainActor
private func detectNewWindows(pid: pid_t) async {
    guard let token: RunSessionGuard = .isServerEnabled, let app = MacApp.allAppsMap[pid] else { return }
    hbakTrace("aero.fastDetect start pid=\(pid)")
    _ = try? await runLightSession(.ax(kAXWindowCreatedNotification), token) {
        guard case .succ(let windows) = try await app.refreshAndGetAliveWindowIds(
            frontmostAppBundleId: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
        ) else { return }
        for (windowId, lifeStatus) in windows {
            try await MacWindow.getOrRegister(windowId: windowId, macApp: app)?.lifeStatus = lifeStatus
        }
    }
    hbakTrace("aero.fastDetect done pid=\(pid)")
}

enum OptimalHideCorner {
    case bottomLeftCorner, bottomRightCorner
}

@MainActor
private func layoutWorkspaces(afterTiling: (@MainActor () -> ())? = nil) async throws {
    if !TrayMenuModel.shared.isEnabled {
        for workspace in Workspace.all {
            workspace.allLeafWindowsRecursive.forEach { ($0 as! MacWindow).unhideFromCorner() } // todo as!
            try await workspace.layoutWorkspace() // Unhide tiling windows from corner
        }
        afterTiling?()
        return
    }
    let monitors = globalUnsortedMonitorInfos
    var monitorToOptimalHideCorner: [Point: OptimalHideCorner] = [:]
    for monitor in monitors {
        let xOff = monitor.width * 0.1
        let yOff = monitor.height * 0.1
        // brc = bottomRightCorner
        let brc1 = monitor.rect.bottomRightCorner + Point(x: 2, y: -yOff)
        let brc2 = monitor.rect.bottomRightCorner + Point(x: -xOff, y: 2)
        let brc3 = monitor.rect.bottomRightCorner + Point(x: 2, y: 2)

        // blc = bottomLeftCorner
        let blc1 = monitor.rect.bottomLeftCorner + Point(x: -2, y: -yOff)
        let blc2 = monitor.rect.bottomLeftCorner + Point(x: xOff, y: 2)
        let blc3 = monitor.rect.bottomLeftCorner + Point(x: -2, y: 2)

        func contains(_ monitor: MonitorInfo, _ point: Point) -> Int { monitor.rect.contains(point) ? 1 : 0 }
        let important = 10

        let corner: OptimalHideCorner =
            monitors.sumOfInt { contains($0, blc1) + contains($0, blc2) + important * contains($0, blc3) } <
            monitors.sumOfInt { contains($0, brc1) + contains($0, brc2) + important * contains($0, brc3) }
            ? .bottomLeftCorner
            : .bottomRightCorner
        monitorToOptimalHideCorner[monitor.rect.topLeftCorner] = corner
    }

    // to reduce flicker, first unhide visible workspaces, then hide invisible ones
    for monitor in monitors {
        let workspace = monitor.visibleWorkspace
        workspace.allLeafWindowsRecursive.forEach { ($0 as! MacWindow).unhideFromCorner() } // todo as!
        try await workspace.layoutWorkspace(.tiling)
    }
    afterTiling?()
    for monitor in monitors {
        try await monitor.visibleWorkspace.layoutWorkspace(.floating)
    }
    for workspace in Workspace.all where !workspace.isVisible {

        // hotfix: A concurrent refresh session may garbage collect the workspace while this loop is suspended
        // todo: drop this hotfix after we linearize all sessions
        guard let monitorInfo = workspace.nodeMonitorInfo else { continue }

        let corner = monitorToOptimalHideCorner[monitorInfo.rect.topLeftCorner] ?? .bottomRightCorner
        for window in workspace.allLeafWindowsRecursive {
            // hbak fork: sessions started by a command only hide what just became invisible. The complete refresh that
            // follows them repeats it for the rest.
            if afterTiling != nil && window.isHiddenInCorner { continue }
            try await (window as! MacWindow).hideInCorner(corner) // todo as!
        }
    }
}

@MainActor
private func normalizeContainers() {
    // Can't do it only for visible workspace because most of the commands support --window-id and --workspace flags
    for workspace in Workspace.all {
        workspace.normalizeContainers()
    }
}
