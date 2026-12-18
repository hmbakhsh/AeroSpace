import Common
import Foundation
import Network

private struct Subscriber {
    let connection: NWConnection
    let events: Set<ServerEventType>
}

@MainActor private var subscribers: [UniqueToken: Subscriber] = [:]

@MainActor
func handleSubscribeAndWaitTillError(_ connection: NWConnection, _ args: SubscribeCmdArgs) async {
    let id = UniqueToken()
    subscribers[id] = Subscriber(connection: connection, events: args.events)
    defer { subscribers.removeValue(forKey: id) }
    if args.sendInitial {
        let f = globalFocus
        for eventType in args.events {
            let event: ServerEvent
            switch eventType {
                case .focusChanged:
                    event = .focusChanged(windowId: f.windowOrNil?.windowId, workspace: f.workspace.name)
                case .workspaceChanged:
                    event = .workspaceChanged(workspace: f.workspace.name, prevWorkspace: f.workspace.name)
                case .modeChanged:
                    event = .modeChanged(mode: activeMode)
                case .focusedMonitorChanged:
                    event = .focusedMonitorChanged(
                        workspace: f.workspace.name,
                        monitorId_oneBased: f.workspace.workspaceMonitorInfo.monitorId_oneBased ?? 0,
                    )
                case .windowsChanged:
                    event = .windowsChanged(currentWindowsForEvent())
                case .windowDetected, .bindingTriggered: continue
            }
            if await connection.writeAtomic(event, jsonEncoder).error != nil {
                return
            }
        }
    }

    // Keep connection alive - wait for client to disconnect
    await connection.readTillError()
}

private let jsonEncoder: JSONEncoder = {
    let e = JSONEncoder()
    e.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
    return e
}()

func broadcastEvent(_ event: ServerEvent) {
    Task.startUnstructured { @MainActor in
        for (id, subscriber) in subscribers {
            guard subscriber.events.contains(event.eventType) else { continue }
            if await subscriber.connection.writeAtomic(event, jsonEncoder).error != nil {
                _ = subscribers.removeValue(forKey: id)
            }
        }
    }
}

// hbak fork: windows-changed. Called at the end of every refresh session, before layout; cheap (one pass over
// the windows, no app queries), and broadcasts only when a window opened, closed or changed workspace.
@MainActor private var lastBroadcastWindows: [ServerEventWindow] = []

@MainActor
func currentWindowsForEvent() -> [ServerEventWindow] {
    Workspace.all.flatMap(\.allInhabitedLeafWindowsRecursive)
        .filter(\.isBound)
        .compactMap { window in
            window.nodeWorkspace.map { ServerEventWindow(windowId: window.windowId, workspace: $0.name, appName: window.app.name ?? "") }
        }
        .sorted { $0.appName != $1.appName ? $0.appName < $1.appName : $0.windowId.rawId < $1.windowId.rawId }
}

@MainActor
func broadcastWindowsChangedIfNeeded() {
    guard subscribers.values.contains(where: { $0.events.contains(.windowsChanged) }) else { return }
    let windows = currentWindowsForEvent()
    if windows == lastBroadcastWindows { return }
    lastBroadcastWindows = windows
    broadcastEvent(.windowsChanged(windows))
}
