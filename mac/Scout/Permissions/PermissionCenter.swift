import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import Observation

@Observable
final class PermissionCenter {
    private(set) var states: [Permission: PermissionState] = [:]
    private(set) var lastGranted: Permission?
    let guide = SettingsGuide()

    private var monitoring: Task<Void, Never>?
    private var returnedFromSettings: Set<Permission> = []
    private var repairing: Set<Permission> = []
    private let defaults = UserDefaults.standard
    private let grantedInEarlierLaunch: Set<Permission>
    private var previewing = false
    private static let launch = UUID().uuidString

    init() {
        grantedInEarlierLaunch = Set(Permission.allCases.filter { UserDefaults.standard.bool(forKey: Self.key("granted", $0)) })
        refresh()
    }

    func state(of permission: Permission) -> PermissionState {
        states[permission] ?? .notRequested
    }

    var grantedCount: Int {
        Permission.allCases.filter { state(of: $0).isGranted }.count
    }

    var allGranted: Bool {
        grantedCount == Permission.allCases.count
    }

    var nextNeeded: Permission? {
        Permission.allCases.first { !state(of: $0).isGranted }
    }

    func startMonitoring() {
        guard monitoring == nil else { return }
        monitoring = Task { [weak self] in
            while !Task.isCancelled {
                self?.refresh()
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    func stopMonitoring() {
        monitoring?.cancel()
        monitoring = nil
    }

    func refresh() {
        guard !previewing else { return }
        for permission in Permission.allCases {
            let previous = states[permission]
            let current = resolveState(of: permission)
            guard previous != current else { continue }
            states[permission] = current
            if current == .granted {
                defaults.set(true, forKey: Self.key("granted", permission))
                defaults.removeObject(forKey: Self.key("switchedOn", permission))
            }
            if current == .granted, previous != nil {
                lastGranted = permission
                guide.complete(permission)
            }
            NSLog("[scout-permissions] %@: %@", permission.rawValue, "\(current)")
        }
    }

    func preview(_ preview: [Permission: PermissionState]?) {
        previewing = preview != nil
        states = preview ?? [:]
        refresh()
    }

    func request(_ permission: Permission) async {
        switch permission {
        case .microphone:
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
            } else {
                NSWorkspace.shared.open(permission.settingsURL)
            }
        case .accessibility:
            if wasRequested(permission) {
                NSWorkspace.shared.open(permission.settingsURL)
            } else {
                let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(options)
            }
            guide.show(for: permission)
        case .screenRecording:
            if wasRequested(permission) {
                NSWorkspace.shared.open(permission.settingsURL)
            } else {
                _ = CGRequestScreenCaptureAccess()
            }
            guide.show(for: permission)
        }
        markRequested(permission)
        refresh()
    }

    func openSettings(for permission: Permission) {
        NSWorkspace.shared.open(permission.settingsURL)
        if permission.usesSystemSettingsToggle {
            guide.show(for: permission, offAndOn: isStale(permission))
        }
        if state(of: permission) == .stale {
            repairing.insert(permission)
            refresh()
        }
    }

    func relaunch() {
        for permission in Permission.allCases where state(of: permission) == .needsRelaunch {
            defaults.set(Self.launch, forKey: Self.key("switchedOn", permission))
        }
        Relauncher.relaunch()
    }

    func noteAppBecameActive() {
        for permission in Permission.allCases where state(of: permission) == .waiting {
            returnedFromSettings.insert(permission)
        }
        guide.hideIfIdle()
        refresh()
    }

    private func resolveState(of permission: Permission) -> PermissionState {
        switch permission {
        case .microphone:
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: return .granted
            case .notDetermined: return .notRequested
            default: return .denied
            }
        case .accessibility:
            if AXIsProcessTrusted() { return .granted }
            if isStale(permission) { return .stale }
            return wasRequested(permission) ? .waiting : .notRequested
        case .screenRecording:
            if CGPreflightScreenCaptureAccess() { return .granted }
            if isStale(permission) {
                return repairing.contains(permission) ? .needsRelaunch : .stale
            }
            guard wasRequested(permission) else { return .notRequested }
            return returnedFromSettings.contains(permission) ? .needsRelaunch : .waiting
        }
    }

    private func isStale(_ permission: Permission) -> Bool {
        if grantedInEarlierLaunch.contains(permission) { return true }
        guard let launch = defaults.string(forKey: Self.key("switchedOn", permission)) else { return false }
        return launch != Self.launch
    }

    private func wasRequested(_ permission: Permission) -> Bool {
        defaults.bool(forKey: Self.key("requested", permission))
    }

    private func markRequested(_ permission: Permission) {
        defaults.set(true, forKey: Self.key("requested", permission))
    }

    private static func key(_ fact: String, _ permission: Permission) -> String {
        "permission.\(fact).\(permission.rawValue)"
    }
}
