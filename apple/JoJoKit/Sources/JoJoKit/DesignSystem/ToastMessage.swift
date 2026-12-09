import Foundation

/// One quiet status/error toast. Non-intrusive by design: no sound, no
/// bounce, a hairline-bordered glass chip that fades and leaves.
public struct ToastMessage: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case info
        case success
        case warning
        case error
    }

    public let id: UUID
    public let kind: Kind
    public let message: String
    /// How long the toast stays before dismissing itself.
    public let duration: TimeInterval

    public init(id: UUID = UUID(), kind: Kind, message: String, duration: TimeInterval? = nil) {
        self.id = id
        self.kind = kind
        self.message = message
        self.duration = duration ?? Self.defaultDuration(for: kind)
    }

    public static func defaultDuration(for kind: Kind) -> TimeInterval {
        switch kind {
        case .error: return 5
        case .warning, .success, .info: return 3
        }
    }

    public var tint: JoJoPalette {
        switch kind {
        case .info: return .iris
        case .success: return .success
        case .warning: return .warning
        case .error: return .error
        }
    }
}
