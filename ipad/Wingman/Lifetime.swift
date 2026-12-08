import AVFoundation
import Foundation
import UserNotifications

/// When this copy of Wingman stops opening. Apps signed with a free Apple ID
/// (SideStore) expire after 7 days unless refreshed; the date is in the
/// provisioning profile SideStore embedded in the app.
enum AppExpiry {
    static let date: Date? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              // a signed wrapper around a plain XML plist: take the plist out
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) else { return nil }
        let plist = data[start.lowerBound..<end.upperBound]
        let profile = try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any]
        return profile?["ExpirationDate"] as? Date
    }()

    /// Warn this close to the end.
    static let warnAhead: TimeInterval = 2 * 24 * 3600

    static var needsWarning: Bool {
        guard let date else { return false }
        return date.timeIntervalSinceNow < warnAhead
    }

    /// "in 1 day", "in 5 hours", "today"…
    static var remainingText: String {
        guard let date else { return "" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    private static let reminderIds = ["wingman.expiry.2d", "wingman.expiry.12h"]

    /// Reminders that ring even if Wingman stays closed: 2 days and 12 hours before.
    static func scheduleReminders() {
        guard let date else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            center.removePendingNotificationRequests(withIdentifiers: reminderIds)
            let aheads: [TimeInterval] = [warnAhead, 12 * 3600]
            for (id, ahead) in zip(reminderIds, aheads) {
                let when = date.addingTimeInterval(-ahead)
                guard when > Date() else { continue }
                let content = UNMutableNotificationContent()
                content.title = "Refresh Wingman in SideStore"
                content.body = "It stops opening \(ahead > 86400 ? "in 2 days" : "in 12 hours"). "
                    + "Connect LocalDevVPN, open SideStore and tap Refresh All."
                content.sound = .default
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: when.timeIntervalSinceNow, repeats: false)
                center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
            }
        }
    }
}

/// "Stay connected in the background": iOS freezes apps a few seconds after
/// they're left, which closes the laptop connection. An app that's playing
/// audio keeps running, so this plays silence (mixed with other sound, so
/// music elsewhere keeps playing) while Wingman is in the background.
final class KeepAlive {
    private var player: AVAudioPlayer?

    func start() {
        guard player == nil else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: [.mixWithOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        player = try? AVAudioPlayer(data: Self.silence())
        player?.numberOfLoops = -1
        player?.volume = 0.01
        player?.play()
    }

    func stop() {
        player?.stop()
        player = nil
    }

    /// One second of silence as a WAV, made here (no sound file needed).
    private static func silence() -> Data {
        let rate = 8_000
        let samples = rate  // 1 s, 16-bit mono
        var data = Data()
        func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36 + samples * 2))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
        put(UInt32(rate)); put(UInt32(rate * 2)); put(UInt16(2)); put(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); put(UInt32(samples * 2))
        data.append(Data(count: samples * 2))
        return data
    }
}
