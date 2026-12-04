import Foundation

/// Built-in public cloud and self-hosted S3 provider presets for one-click connection setup.
public enum S3ProviderPreset: String, CaseIterable, Identifiable, Sendable {
    case custom
    case aws
    case cloudflareR2
    case aliyunOSS
    case tencentCOS
    case huaweiOBS
    case volcengineTOS
    case backblazeB2
    case digitalOceanSpaces
    case wasabi
    case googleCloudStorage
    case qiniuKodo

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .custom: return "自定义 / MinIO / Ceph / SeaweedFS"
        case .aws: return "Amazon S3 (AWS)"
        case .cloudflareR2: return "Cloudflare R2"
        case .aliyunOSS: return "阿里云 OSS (S3 兼容)"
        case .tencentCOS: return "腾讯云 COS (S3 兼容)"
        case .huaweiOBS: return "华为云 OBS (S3 兼容)"
        case .volcengineTOS: return "火山引擎 TOS (S3 兼容)"
        case .backblazeB2: return "Backblaze B2"
        case .digitalOceanSpaces: return "DigitalOcean Spaces"
        case .wasabi: return "Wasabi"
        case .googleCloudStorage: return "Google Cloud Storage (HMAC)"
        case .qiniuKodo: return "七牛云 Kodo (S3 兼容)"
        }
    }

    public var defaultEndpoint: String {
        switch self {
        case .custom: return "http://127.0.0.1:9000"
        case .aws: return "https://s3.us-east-1.amazonaws.com"
        case .cloudflareR2: return "https://<account-id>.r2.cloudflarestorage.com"
        case .aliyunOSS: return "https://oss-cn-hangzhou.aliyuncs.com"
        case .tencentCOS: return "https://cos.ap-guangzhou.myqcloud.com"
        case .huaweiOBS: return "https://obs.cn-north-4.myhuaweicloud.com"
        case .volcengineTOS: return "https://tos-s3-cn-beijing.volces.com"
        case .backblazeB2: return "https://s3.us-west-004.backblazeb2.com"
        case .digitalOceanSpaces: return "https://nyc3.digitaloceanspaces.com"
        case .wasabi: return "https://s3.us-east-1.wasabisys.com"
        case .googleCloudStorage: return "https://storage.googleapis.com"
        case .qiniuKodo: return "https://s3.cn-east-1.qiniucs.com"
        }
    }

    public var defaultRegion: String {
        switch self {
        case .custom: return "us-east-1"
        case .aws: return "us-east-1"
        case .cloudflareR2: return "auto"
        case .aliyunOSS: return "oss-cn-hangzhou"
        case .tencentCOS: return "ap-guangzhou"
        case .huaweiOBS: return "cn-north-4"
        case .volcengineTOS: return "cn-beijing"
        case .backblazeB2: return "us-west-004"
        case .digitalOceanSpaces: return "nyc3"
        case .wasabi: return "us-east-1"
        case .googleCloudStorage: return "auto"
        case .qiniuKodo: return "cn-east-1"
        }
    }

    public var defaultForcePathStyle: Bool {
        switch self {
        case .custom, .cloudflareR2:
            return true
        case .aws, .aliyunOSS, .tencentCOS, .huaweiOBS, .volcengineTOS,
             .backblazeB2, .digitalOceanSpaces, .wasabi, .googleCloudStorage, .qiniuKodo:
            return false
        }
    }

    public var usageHint: String {
        switch self {
        case .custom:
            return "适用于自建 MinIO / Ceph RGW / SeaweedFS / Garage / RustFS，通常需要开启 Path-Style。"
        case .aws:
            return "填写对应区域入口（如 s3.ap-southeast-1.amazonaws.com）；即使账号下有其他区域的桶，Halcyon 也会自动识别并切换区域重试。"
        case .cloudflareR2:
            return "请将 <account-id> 替换为你的 Cloudflare Account ID，Region 保持 auto 即可。"
        case .aliyunOSS:
            return "请填写不带 Bucket 前缀的区域外网域名（如 https://oss-cn-hangzhou.aliyuncs.com），Region 保持 oss-<地域>，并关闭 Path-Style。"
        case .tencentCOS:
            return "填写对应地域域名（如 https://cos.ap-guangzhou.myqcloud.com）并关闭 Path-Style；列举全部存储桶时 Halcyon 会自动走全局服务域名。"
        case .huaweiOBS:
            return "填写区域 S3 接入域名（如 https://obs.cn-north-4.myhuaweicloud.com），关闭 Path-Style。"
        case .volcengineTOS:
            return "请使用 S3 兼容域名（如 https://tos-s3-cn-beijing.volces.com），Region 填地域代号并关闭 Path-Style。"
        case .backblazeB2:
            return "填写 B2 S3 兼容端点（如 https://s3.us-west-004.backblazeb2.com），使用 Application Key ID 与 Key。"
        case .digitalOceanSpaces:
            return "填写数据中心根域名（如 https://nyc3.digitaloceanspaces.com），勿包含 Space 名称前缀。"
        case .wasabi:
            return "填写对应区域 S3 服务域名（如 https://s3.us-east-1.wasabisys.com），关闭 Path-Style。"
        case .googleCloudStorage:
            return "使用 https://storage.googleapis.com，并在 GCS 后台生成互操作性（HMAC）密钥，Region 填 auto。"
        case .qiniuKodo:
            return "请使用七牛云 S3 兼容域名（如 https://s3.cn-east-1.qiniucs.com），关闭 Path-Style。"
        }
    }
}

/// Logical folder in the left sidebar for grouping saved S3 connections.
public struct ConnectionFolder: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var isExpanded: Bool
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        isExpanded: Bool = true,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.isExpanded = isExpanded
        self.createdAt = createdAt
    }
}

/// Represents a saved S3-compatible connection configuration.
/// Note: `secretKey` is stored encrypted separately via `CredentialVault`.
public struct ConnectionProfile: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var endpoint: String
    public var region: String
    public var accessKey: String
    public var defaultBucket: String
    public var defaultPrefix: String
    public var customBuckets: [String]
    public var forcePathStyle: Bool
    public var allowInsecureSSL: Bool
    public var folderId: UUID?
    public var createdAt: Date

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case endpoint
        case region
        case accessKey
        case defaultBucket
        case defaultPrefix
        case customBuckets
        case forcePathStyle
        case allowInsecureSSL
        case folderId
        case createdAt
    }

    public init(
        id: UUID = UUID(),
        name: String,
        endpoint: String,
        region: String = "us-east-1",
        accessKey: String,
        defaultBucket: String = "",
        defaultPrefix: String = "",
        customBuckets: [String] = [],
        forcePathStyle: Bool = true,
        allowInsecureSSL: Bool = false,
        folderId: UUID? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.endpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedRegion = region.trimmingCharacters(in: .whitespacesAndNewlines)
        self.region = trimmedRegion.isEmpty ? "us-east-1" : trimmedRegion
        self.accessKey = accessKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.defaultBucket = defaultBucket.trimmingCharacters(in: .whitespacesAndNewlines)
        self.defaultPrefix = Self.normalizedPrefix(defaultPrefix)
        self.customBuckets = Self.normalizedCustomBuckets(customBuckets)
        self.forcePathStyle = forcePathStyle
        self.allowInsecureSSL = allowInsecureSSL
        self.folderId = folderId
        self.createdAt = createdAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawId = try container.decode(UUID.self, forKey: .id)
        let rawName = try container.decode(String.self, forKey: .name)
        let rawEndpoint = try container.decode(String.self, forKey: .endpoint)
        let rawRegion = try container.decodeIfPresent(String.self, forKey: .region) ?? "us-east-1"
        let rawAccessKey = try container.decode(String.self, forKey: .accessKey)
        let rawDefaultBucket = try container.decodeIfPresent(String.self, forKey: .defaultBucket) ?? ""
        let rawDefaultPrefix = try container.decodeIfPresent(String.self, forKey: .defaultPrefix) ?? ""
        let rawCustomBuckets = try container.decodeIfPresent([String].self, forKey: .customBuckets) ?? []
        let rawForcePathStyle = try container.decodeIfPresent(Bool.self, forKey: .forcePathStyle) ?? true
        let rawAllowInsecureSSL = try container.decodeIfPresent(Bool.self, forKey: .allowInsecureSSL) ?? false
        let rawFolderId = try container.decodeIfPresent(UUID.self, forKey: .folderId)
        let rawCreatedAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()

        self.init(
            id: rawId,
            name: rawName,
            endpoint: rawEndpoint,
            region: rawRegion,
            accessKey: rawAccessKey,
            defaultBucket: rawDefaultBucket,
            defaultPrefix: rawDefaultPrefix,
            customBuckets: rawCustomBuckets,
            forcePathStyle: rawForcePathStyle,
            allowInsecureSSL: rawAllowInsecureSSL,
            folderId: rawFolderId,
            createdAt: rawCreatedAt
        )
    }

    /// Normalizes a list of manually entered bucket names by trimming whitespace and deduplicating while preserving order.
    public static func normalizedCustomBuckets(_ raw: [String]) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []
        for entry in raw {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            result.append(trimmed)
        }
        return result
    }

    /// Normalizes a prefix by trimming leading slashes and ensuring non-empty prefixes end with "/".
    public static func normalizedPrefix(_ raw: String) -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix("/") {
            cleaned.removeFirst()
        }
        guard !cleaned.isEmpty else { return "" }
        if !cleaned.hasSuffix("/") {
            cleaned.append("/")
        }
        return cleaned
    }

    /// Returns display host and port extracted from the endpoint URL.
    public var displayEndpointHost: String {
        guard let url = URL(string: endpoint), let host = url.host else {
            return endpoint
        }
        if let port = url.port {
            return "\(host):\(port)"
        }
        return host
    }

    /// Infers the matching public cloud provider preset from an endpoint host.
    public static func inferProviderPreset(endpoint: String) -> S3ProviderPreset {
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let host = URL(string: trimmed)?.host?.lowercased(), !host.isEmpty else {
            return .custom
        }
        if host.hasSuffix(".r2.cloudflarestorage.com") { return .cloudflareR2 }
        if host.hasSuffix(".aliyuncs.com") { return .aliyunOSS }
        if host.hasSuffix(".myqcloud.com") { return .tencentCOS }
        if host.hasSuffix(".myhuaweicloud.com") { return .huaweiOBS }
        if host.hasSuffix(".volces.com") { return .volcengineTOS }
        if host.hasSuffix(".backblazeb2.com") { return .backblazeB2 }
        if host.hasSuffix(".digitaloceanspaces.com") { return .digitalOceanSpaces }
        if host.hasSuffix(".wasabisys.com") { return .wasabi }
        if host == "storage.googleapis.com" || host.hasSuffix(".storage.googleapis.com") { return .googleCloudStorage }
        if host.hasSuffix(".qiniucs.com") { return .qiniuKodo }
        if host == "s3.amazonaws.com" || host.hasSuffix(".amazonaws.com") || host.hasSuffix(".amazonaws.com.cn") {
            return .aws
        }
        return .custom
    }

    /// Extracts an S3 signing region from well-known public cloud endpoint hosts when unambiguous.
    public static func inferRegion(fromEndpoint endpoint: String) -> String? {
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let host = URL(string: trimmed)?.host?.lowercased(), !host.isEmpty else {
            return nil
        }

        if host.hasSuffix(".r2.cloudflarestorage.com") || host == "storage.googleapis.com" || host.hasSuffix(".storage.googleapis.com") {
            return "auto"
        }

        let labels = host.split(separator: ".").map(String.init)

        // Aliyun OSS: oss-cn-hangzhou.aliyuncs.com or bucket.oss-cn-hangzhou.aliyuncs.com
        if host.hasSuffix(".aliyuncs.com"),
           let ossLabel = labels.first(where: { $0.hasPrefix("oss-") && $0.count > 4 }) {
            return ossLabel
        }

        // Tencent COS: cos.ap-guangzhou.myqcloud.com or bucket.cos.ap-guangzhou.myqcloud.com
        if host.hasSuffix(".myqcloud.com"),
           let cosIdx = labels.firstIndex(of: "cos"),
           cosIdx + 1 < labels.count {
            let candidate = labels[cosIdx + 1]
            if candidate != "myqcloud" && candidate != "service" {
                return candidate
            }
        }

        // Huawei OBS: obs.cn-north-4.myhuaweicloud.com
        if host.hasSuffix(".myhuaweicloud.com"),
           let obsIdx = labels.firstIndex(of: "obs"),
           obsIdx + 1 < labels.count {
            let candidate = labels[obsIdx + 1]
            if candidate != "myhuaweicloud" {
                return candidate
            }
        }

        // Volcengine TOS: tos-s3-cn-beijing.volces.com or tos-cn-beijing.volces.com
        if host.hasSuffix(".volces.com") {
            if let s3Label = labels.first(where: { $0.hasPrefix("tos-s3-") && $0.count > 7 }) {
                return String(s3Label.dropFirst("tos-s3-".count))
            }
            if let tosLabel = labels.first(where: { $0.hasPrefix("tos-") && $0.count > 4 }) {
                return String(tosLabel.dropFirst("tos-".count))
            }
        }

        // DigitalOcean Spaces: nyc3.digitaloceanspaces.com or bucket.nyc3.digitaloceanspaces.com
        if host.hasSuffix(".digitaloceanspaces.com") {
            if labels.count == 3 {
                return labels[0]
            } else if labels.count >= 4 {
                return labels[labels.count - 3]
            }
        }

        // AWS / Backblaze B2 / Wasabi / Qiniu: s3.<region>.domain
        if host.hasSuffix(".amazonaws.com") ||
            host.hasSuffix(".amazonaws.com.cn") ||
            host.hasSuffix(".backblazeb2.com") ||
            host.hasSuffix(".wasabisys.com") ||
            host.hasSuffix(".qiniucs.com") {
            if let s3Idx = labels.firstIndex(of: "s3"), s3Idx + 1 < labels.count {
                var next = labels[s3Idx + 1]
                if (next == "dualstack" || next == "accelerate"), s3Idx + 2 < labels.count {
                    next = labels[s3Idx + 2]
                }
                if next != "amazonaws" && next != "backblazeb2" && next != "wasabisys" && next != "qiniucs" {
                    return next
                }
            }
            if host == "s3.amazonaws.com" {
                return "us-east-1"
            }
        }

        return nil
    }

    /// Detects when the user mistakenly entered a bucket-prefixed Virtual-Hosted URL as the Endpoint.
    public static func detectBucketPrefixedEndpointWarning(
        endpoint: String,
        bucket: String,
        forcePathStyle: Bool
    ) -> String? {
        let cleanBucket = bucket.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !forcePathStyle, !cleanBucket.isEmpty else { return nil }
        let trimmedEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let host = URL(string: trimmedEndpoint)?.host?.lowercased(), !host.isEmpty else {
            return nil
        }
        if host.hasPrefix("\(cleanBucket).") {
            return "检测到 Endpoint 已包含 Bucket 前缀「\(cleanBucket).」，请改为不含 Bucket 的区域接入域名（例如 https://oss-cn-hangzhou.aliyuncs.com），否则可能导致签名或域名拼接错误。"
        }
        return nil
    }
}

/// Saved favorite bucket + prefix bookmark for quick navigation.
public struct BookmarkItem: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var title: String
    public var connectionId: UUID
    public var bucket: String
    public var prefix: String
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        title: String,
        connectionId: UUID,
        bucket: String,
        prefix: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.connectionId = connectionId
        self.bucket = bucket
        self.prefix = ConnectionProfile.normalizedPrefix(prefix)
        self.createdAt = createdAt
    }

    public var displayLocation: String {
        prefix.isEmpty ? bucket : "\(bucket)/\(prefix)"
    }
}

public enum BrowserViewMode: String, Codable, CaseIterable, Sendable {
    case treeList
    case columns
}

/// Serializable snapshot of a single open browser tab.
public struct SavedSessionState: Codable, Hashable, Sendable {
    public var connectionId: UUID
    public var bucket: String
    public var prefix: String
    public var viewMode: BrowserViewMode?

    public init(connectionId: UUID, bucket: String, prefix: String, viewMode: BrowserViewMode? = nil) {
        self.connectionId = connectionId
        self.bucket = bucket
        self.prefix = ConnectionProfile.normalizedPrefix(prefix)
        self.viewMode = viewMode
    }
}

/// Serializable snapshot of all open tabs and active tab index.
public struct SavedWorkspaceState: Codable, Sendable {
    public var tabs: [SavedSessionState]
    public var activeIndex: Int?

    public init(tabs: [SavedSessionState], activeIndex: Int?) {
        self.tabs = tabs
        self.activeIndex = activeIndex
    }
}
