import AppKit
import Quartz
import UserNotifications

/// Mitteilungen über UNUserNotificationCenter. Fragt beim ersten Mal nach der Erlaubnis.
@MainActor
enum Notifier {
    private static let delegate = NotifierDelegate()

    /// `done(false)`: keine Erlaubnis (oder kein App-Bundle), der Aufrufer zeigt den Text selbst.
    static func post(title: String, body: String, done: @escaping @MainActor @Sendable (Bool) -> Void) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { done(false); return }
        let center = UNUserNotificationCenter.current()
        center.delegate = delegate
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else {
                DispatchQueue.main.async { done(false) }
                return
            }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request) { error in
                DispatchQueue.main.async { done(error == nil) }
            }
        }
    }
}

/// Mitteilung auch zeigen, während gibby aktiv ist (z. B. Einstellungen offen).
private final class NotifierDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }
}

/// Quick Look einer Datei über QLPreviewPanel. Der App-Delegate übernimmt die Steuerung des Panels.
@MainActor
final class QuickLook: NSObject, QLPreviewPanelDataSource {
    static let shared = QuickLook()
    /// Nur auf dem Hauptthread gesetzt und gelesen (das Panel fragt dort).
    private nonisolated(unsafe) var url: URL?

    func show(_ path: String) {
        url = URL(fileURLWithPath: path)
        guard let panel = QLPreviewPanel.shared() else { return }
        NSApp.activate(ignoringOtherApps: true)
        panel.updateController()
        if panel.dataSource == nil { panel.dataSource = self }
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    func begin(_ panel: QLPreviewPanel) {
        panel.dataSource = self
        panel.reloadData()
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { url == nil ? 0 : 1 }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        url.map { $0 as NSURL }
    }
}
