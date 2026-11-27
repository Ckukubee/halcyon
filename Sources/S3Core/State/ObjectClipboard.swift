import Combine
import Foundation

/// Stores S3 objects copied from any browser session for pasting into the same or a different connection/tab.
@MainActor
public final class ObjectClipboard: ObservableObject {
    public struct Payload: Sendable {
        public let sourceConnection: ConnectionProfile
        public let sourceSecretKey: String
        public let sourceSessionToken: String?
        public let sourceBucket: String
        public let sourcePrefix: String
        public let items: [S3ObjectItem]
        public let copiedAt: Date

        public init(
            sourceConnection: ConnectionProfile,
            sourceSecretKey: String,
            sourceSessionToken: String? = nil,
            sourceBucket: String,
            sourcePrefix: String,
            items: [S3ObjectItem],
            copiedAt: Date = Date()
        ) {
            self.sourceConnection = sourceConnection
            self.sourceSecretKey = sourceSecretKey
            self.sourceSessionToken = sourceSessionToken
            self.sourceBucket = sourceBucket
            self.sourcePrefix = ConnectionProfile.normalizedPrefix(sourcePrefix)
            self.items = items
            self.copiedAt = copiedAt
        }
    }

    @Published public private(set) var payload: Payload? = nil

    public init() {}

    public func copy(
        items: [S3ObjectItem],
        connection: ConnectionProfile,
        secretKey: String,
        sessionToken: String? = nil,
        bucket: String,
        prefix: String
    ) {
        guard !items.isEmpty, !bucket.isEmpty else { return }
        payload = Payload(
            sourceConnection: connection,
            sourceSecretKey: secretKey,
            sourceSessionToken: sessionToken,
            sourceBucket: bucket,
            sourcePrefix: prefix,
            items: items
        )
    }

    public func clear() {
        payload = nil
    }

    public var summaryText: String? {
        guard let payload else { return nil }
        return "已复制 \(payload.items.count) 项 (\(payload.sourceConnection.name) / \(payload.sourceBucket))"
    }
}
