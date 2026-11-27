import Foundation

/// Represents an S3 Bucket returned by ListBuckets.
public struct S3Bucket: Identifiable, Hashable, Sendable {
    public var id: String { name }
    public let name: String
    public let creationDate: Date?

    public init(name: String, creationDate: Date? = nil) {
        self.name = name
        self.creationDate = creationDate
    }
}

/// Represents a folder (CommonPrefix) or file object in an S3 listing.
public struct S3ObjectItem: Identifiable, Hashable, Sendable {
    public var id: String { key }
    public let key: String
    public let name: String
    public let isFolder: Bool
    public let size: Int64
    public let lastModified: Date?
    public let etag: String?
    public let storageClass: String?

    public init(
        key: String,
        name: String,
        isFolder: Bool,
        size: Int64 = 0,
        lastModified: Date? = nil,
        etag: String? = nil,
        storageClass: String? = nil
    ) {
        self.key = key
        self.name = name
        self.isFolder = isFolder
        self.size = size
        self.lastModified = lastModified
        self.etag = etag
        self.storageClass = storageClass
    }

    public var fileExtension: String {
        guard !isFolder else { return "" }
        return (name as NSString).pathExtension.lowercased()
    }

    public var isImagePreviewable: Bool {
        guard !isFolder else { return false }
        return Self.imageExtensions.contains(fileExtension)
    }

    public var isTextPreviewable: Bool {
        guard !isFolder else { return false }
        if Self.textExtensions.contains(fileExtension) {
            return true
        }
        let lower = name.lowercased()
        return lower == "dockerfile" || lower == "makefile" || lower == ".gitignore" || lower == ".env"
    }

    public var isPDF: Bool {
        !isFolder && fileExtension == "pdf"
    }

    public var isQuickLookPreviewable: Bool {
        guard !isFolder else { return false }
        return Self.quickLookExtensions.contains(fileExtension)
    }

    public var formattedSize: String {
        if isFolder { return "--" }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "svg", "ico", "bmp", "tiff"
    ]

    private static let textExtensions: Set<String> = [
        "txt", "log", "json", "yaml", "yml", "xml", "md", "markdown",
        "csv", "tsv", "conf", "cfg", "ini", "toml", "properties",
        "sql", "sh", "bash", "zsh", "py", "js", "jsx", "ts", "tsx",
        "swift", "go", "rs", "java", "kt", "c", "cpp", "h", "hpp",
        "html", "css", "scss", "env", "gitignore"
    ]

    private static let quickLookExtensions: Set<String> = [
        "pdf",
        "doc", "docx", "docm", "dot", "dotx",
        "xls", "xlsx", "xlsm", "xlt", "xltx",
        "ppt", "pptx", "pptm", "pot", "potx", "pps", "ppsx",
        "rtf", "rtfd",
        "pages", "numbers", "key",
        "odt", "ods", "odp",
        "heic", "heif",
        "mp4", "mov", "m4v", "mp3", "m4a", "wav", "aac"
    ]
}

/// Paginated response from ListObjectsV2.
public struct ListObjectsPage: Sendable {
    public let folders: [S3ObjectItem]
    public let files: [S3ObjectItem]
    public let isTruncated: Bool
    public let nextContinuationToken: String?

    public init(
        folders: [S3ObjectItem],
        files: [S3ObjectItem],
        isTruncated: Bool,
        nextContinuationToken: String?
    ) {
        self.folders = folders
        self.files = files
        self.isTruncated = isTruncated
        self.nextContinuationToken = nextContinuationToken
    }
}

/// Metadata returned by HeadObject.
public struct S3ObjectMetadata: Sendable, Hashable {
    public let key: String
    public let contentLength: Int64
    public let contentType: String
    public let etag: String?
    public let lastModified: Date?
    public let userMetadata: [String: String]

    public init(
        key: String,
        contentLength: Int64,
        contentType: String,
        etag: String?,
        lastModified: Date?,
        userMetadata: [String: String]
    ) {
        self.key = key
        self.contentLength = contentLength
        self.contentType = contentType
        self.etag = etag
        self.lastModified = lastModified
        self.userMetadata = userMetadata
    }
}

/// Result of fetching an online preview for an object.
public enum S3PreviewContent: Sendable {
    case image(Data)
    case text(content: String, isTruncated: Bool, totalSize: Int64, isLossyDecoded: Bool = false)
    case quickLookFile(URL)
    case deferredQuickLook(totalSize: Int64)
    case unsupported(reason: String)
}

/// Aggregated statistics for a virtual directory prefix.
public struct FolderStats: Sendable, Hashable {
    public let totalBytes: Int64
    public let fileCount: Int

    public init(totalBytes: Int64, fileCount: Int) {
        self.totalBytes = totalBytes
        self.fileCount = fileCount
    }

    public var formattedSummary: String {
        let sizeText = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
        return "\(sizeText) (\(fileCount) 个文件)"
    }
}

/// Conflict resolution strategy when uploading or pasting objects with colliding names.
public enum UploadConflictResolution: String, CaseIterable, Sendable {
    case overwrite
    case skip
    case keepBoth
}

/// Structured S3 protocol & client errors.
public enum S3Error: LocalizedError, Sendable {
    case invalidEndpoint(String)
    case httpError(statusCode: Int, code: String, message: String)
    case xmlParseError(String)
    case partialDeleteFailure([(key: String, code: String, message: String)])
    case networkError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint(let detail):
            return "无效的连接地址: \(detail)"
        case .httpError(let statusCode, let code, let message):
            if code.isEmpty && message.isEmpty {
                return "HTTP 错误 (\(statusCode))"
            }
            if message.isEmpty {
                return "S3 错误 (\(statusCode)): \(code)"
            }
            return "S3 错误 (\(statusCode) \(code)): \(message)"
        case .xmlParseError(let detail):
            return "XML 响应解析失败: \(detail)"
        case .partialDeleteFailure(let failures):
            let preview = failures.prefix(3).map { "\($0.key): \($0.code)" }.joined(separator: "; ")
            return "部分对象删除失败 (\(failures.count) 项): \(preview)"
        case .networkError(let detail):
            return "网络请求失败: \(detail)"
        }
    }
}
