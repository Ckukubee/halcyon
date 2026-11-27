import Foundation

/// Direction of a background transfer task.
public enum TransferDirection: String, Codable, Sendable {
    case upload
    case download
    case crossCopy
}

/// Lifecycle state of a transfer task.
public enum TransferStatus: Equatable, Sendable {
    case queued
    case inProgress
    case completed
    case failed(String)
    case cancelled

    public var isFinished: Bool {
        switch self {
        case .completed, .failed, .cancelled:
            return true
        case .queued, .inProgress:
            return false
        }
    }

    public var isActive: Bool {
        switch self {
        case .queued, .inProgress:
            return true
        case .completed, .failed, .cancelled:
            return false
        }
    }
}

/// Represents a single file upload, empty folder creation, or file download task.
public struct TransferTask: Identifiable, Sendable {
    public let id: UUID
    public let direction: TransferDirection
    public let connectionId: UUID
    public let connectionName: String
    public let bucket: String
    public let key: String
    public let parentPrefix: String
    public let localURL: URL
    public let isEmptyFolderMarker: Bool
    public let isDirectoryExpansionTask: Bool
    public let contentType: String?
    public let sourceBucket: String?
    public let sourceKey: String?
    public var isMultipart: Bool
    public var totalBytes: Int64
    public var transferredBytes: Int64
    public var bytesPerSecond: Double
    public var status: TransferStatus
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        direction: TransferDirection,
        connectionId: UUID,
        connectionName: String,
        bucket: String,
        key: String,
        parentPrefix: String,
        localURL: URL,
        isEmptyFolderMarker: Bool = false,
        isDirectoryExpansionTask: Bool = false,
        contentType: String? = nil,
        sourceBucket: String? = nil,
        sourceKey: String? = nil,
        isMultipart: Bool = false,
        totalBytes: Int64 = 0,
        transferredBytes: Int64 = 0,
        bytesPerSecond: Double = 0,
        status: TransferStatus = .queued,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.direction = direction
        self.connectionId = connectionId
        self.connectionName = connectionName
        self.bucket = bucket
        self.key = key
        self.parentPrefix = parentPrefix
        self.localURL = localURL
        self.isEmptyFolderMarker = isEmptyFolderMarker
        self.isDirectoryExpansionTask = isDirectoryExpansionTask
        self.contentType = contentType
        self.sourceBucket = sourceBucket
        self.sourceKey = sourceKey
        self.isMultipart = isMultipart
        self.totalBytes = totalBytes
        self.transferredBytes = transferredBytes
        self.bytesPerSecond = bytesPerSecond
        self.status = status
        self.createdAt = createdAt
    }

    public var fileName: String {
        if isEmptyFolderMarker || isDirectoryExpansionTask {
            let trimmed = key.hasSuffix("/") ? String(key.dropLast()) : key
            return (trimmed as NSString).lastPathComponent + "/"
        }
        return (key as NSString).lastPathComponent
    }

    public var progressFraction: Double {
        if status == .completed { return 1.0 }
        guard totalBytes > 0 else { return 0.0 }
        return min(1.0, max(0.0, Double(transferredBytes) / Double(totalBytes)))
    }

    public var formattedSpeed: String {
        guard status == .inProgress, bytesPerSecond > 0 else { return "" }
        let formatted = ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file)
        return "\(formatted)/s"
    }
}
