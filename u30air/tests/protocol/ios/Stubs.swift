import Foundation

// UI-only collaborators of the copied declarations. None of them is on the wire.
enum AppLanguage { case zh, en, system }
enum L10n {
    static var effectiveLanguage: AppLanguage { .zh }
    static func t(_ key: String) -> String { key }
}
enum AppInformation { static let version = "fixture" }
enum CallRecordingSide { case uplink, downlink }
final class CallRecordingTap: @unchecked Sendable {
    func append(_ pcm: Data, side: CallRecordingSide, at uptime: TimeInterval = 0) {}
    func finish() {}
}
