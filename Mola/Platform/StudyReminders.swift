import UserNotifications

enum StudyReminders {
    static func cancelLegacyNotifications() {
        let identifiers = (0..<56).map { "mola.study.reminder.\($0)" }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
    }
}
