// ============================================================================
// File: MacOSNotifier.swift
// Module: Layer 3 (Telemetry & Domain Engine / Notifications)
// Purpose: Adapter for native macOS UserNotifications banners and sound alerts
//          with bundle detection ensuring safe operation when run outside .app.
// Concurrency: Main thread / UNUserNotificationCenter completion callbacks.
// ============================================================================

import Foundation
import UserNotifications

// MARK: - Native macOS Notifications

/// Manages native macOS UserNotifications desktop banners and alerts.
final class MacOSNotifier: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = MacOSNotifier()

    private let pendingLock = NSLock()
    private var authRequestCompleted = false
    private var pendingRequests: [(title: String, subtitle: String, body: String, identifier: String, isCritical: Bool, playSound: Bool, driveKey: String?, issueCode: String?, completion: (() -> Void)?)] = []

    static var hasValidAppBundle: Bool {
        guard Bundle.main.bundleIdentifier != nil else { return false }
        if Bundle.main.bundleURL.pathExtension == "app" {
            return true
        }
        if let execURL = Bundle.main.executableURL?.resolvingSymlinksInPath(),
           execURL.path.contains(".app/Contents/MacOS/") {
            return true
        }
        return false
    }

    static let alertCategoryIdentifier = "DISK_HEALTH_ALERT"
    static let inspectActionIdentifier = "INSPECT_DRIVE"
    static let snooze4hActionIdentifier = "SNOOZE_4H"
    static let snooze24hActionIdentifier = "SNOOZE_24H"
    static let inspectDriveNotificationName = Notification.Name("DiskHealthMonitorInspectDrive")

    override private init() {
        super.init()
        guard MacOSNotifier.hasValidAppBundle else { return }
        let configure: () -> Void = { [weak self] in
            guard let self = self else { return }
            let center = UNUserNotificationCenter.current()
            center.delegate = self
            let inspectAction = UNNotificationAction(identifier: Self.inspectActionIdentifier, title: "Inspect Drive", options: [.foreground])
            let snooze4h = UNNotificationAction(identifier: Self.snooze4hActionIdentifier, title: "Snooze 4h", options: [])
            let snooze24h = UNNotificationAction(identifier: Self.snooze24hActionIdentifier, title: "Snooze 24h", options: [])
            let category = UNNotificationCategory(
                identifier: Self.alertCategoryIdentifier,
                actions: [inspectAction, snooze4h, snooze24h],
                intentIdentifiers: [],
                options: []
            )
            center.setNotificationCategories([category])
            center.requestAuthorization(options: [.alert, .sound, .badge]) { _, error in
                if let err = error {
                    ConfigManager.shared.log("Notification authorization error: \(err.localizedDescription)")
                }
                self.pendingLock.lock()
                self.authRequestCompleted = true
                let queued = self.pendingRequests
                self.pendingRequests.removeAll()
                self.pendingLock.unlock()
                for q in queued {
                    self.deliverNotification(
                        title: q.title,
                        subtitle: q.subtitle,
                        body: q.body,
                        identifier: q.identifier,
                        isCritical: q.isCritical,
                        playSound: q.playSound,
                        driveKey: q.driveKey,
                        issueCode: q.issueCode,
                        completion: q.completion
                    )
                }
            }
        }
        if Thread.isMainThread {
            configure()
        } else {
            DispatchQueue.main.async(execute: configure)
        }
    }

    func postNotification(
        title: String,
        subtitle: String,
        body: String,
        identifier: String = "disk-health-status",
        isCritical: Bool = false,
        playSound: Bool = true,
        driveKey: String? = nil,
        issueCode: String? = nil,
        completion: (() -> Void)? = nil
    ) {
        guard MacOSNotifier.hasValidAppBundle else {
            ConfigManager.shared.log("Skipping desktop banner (process is not running inside an .app bundle): \(title)")
            completion?()
            return
        }

        deliverNotification(
            title: title,
            subtitle: subtitle,
            body: body,
            identifier: identifier,
            isCritical: isCritical,
            playSound: playSound,
            driveKey: driveKey,
            issueCode: issueCode,
            completion: completion
        )
    }

    private func deliverNotification(
        title: String,
        subtitle: String,
        body: String,
        identifier: String,
        isCritical: Bool,
        playSound: Bool,
        driveKey: String?,
        issueCode: String?,
        completion: (() -> Void)?
    ) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { [weak self] settings in
            if settings.authorizationStatus == .notDetermined, let self = self {
                self.pendingLock.lock()
                let alreadyCompleted = self.authRequestCompleted
                if !alreadyCompleted {
                    self.pendingRequests.append((title, subtitle, body, identifier, isCritical, playSound, driveKey, issueCode, completion))
                    self.pendingLock.unlock()
                    return
                }
                self.pendingLock.unlock()
            }
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
                ConfigManager.shared.log("Desktop notification suppressed (authorizationStatus=\(settings.authorizationStatus.rawValue)): \(title)")
                completion?()
                return
            }

            let content = UNMutableNotificationContent()
            content.title = title
            if !subtitle.isEmpty { content.subtitle = subtitle }
            content.body = body
            if playSound {
                content.sound = UNNotificationSound.default
            }
            if isCritical {
                content.interruptionLevel = .timeSensitive
            }
            var userInfo: [AnyHashable: Any] = [:]
            if let dk = driveKey, !dk.isEmpty { userInfo["driveKey"] = dk }
            if let code = issueCode, !code.isEmpty { userInfo["issueCode"] = code }
            if !userInfo.isEmpty {
                content.userInfo = userInfo
                if issueCode != "RECOVERED" {
                    content.categoryIdentifier = Self.alertCategoryIdentifier
                }
            }

            let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
            center.add(request) { error in
                if let error = error {
                    ConfigManager.shared.log("Failed to deliver native notification: \(error.localizedDescription)")
                }
                completion?()
            }
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        let userInfo = response.notification.request.content.userInfo
        let driveKey = userInfo["driveKey"] as? String ?? ""
        let issueCode = userInfo["issueCode"] as? String ?? "*"

        switch response.actionIdentifier {
        case Self.snooze4hActionIdentifier:
            if !driveKey.isEmpty {
                DiskHealthMonitor.shared.snoozeAlert(driveKey: driveKey, issueCode: issueCode, durationSeconds: 4 * 3600)
            }
        case Self.snooze24hActionIdentifier:
            if !driveKey.isEmpty {
                DiskHealthMonitor.shared.snoozeAlert(driveKey: driveKey, issueCode: issueCode, durationSeconds: 24 * 3600)
            }
        case Self.inspectActionIdentifier, UNNotificationDefaultActionIdentifier:
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: Self.inspectDriveNotificationName, object: nil, userInfo: ["driveKey": driveKey])
            }
        default:
            break
        }
        completionHandler()
    }
}
