import CryptoKit
import Foundation

/// Pure Swift AWS Signature Version 4 implementation for S3 and S3-compatible services.
public enum AWSV4Signer {
    public struct RequestComponents: Sendable {
        public let url: URL
        public let hostHeader: String
        public let canonicalURI: String
        public let canonicalQueryString: String
    }

    private static let amzDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter
    }()

    private static let dateStampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd"
        return formatter
    }()

    /// Strict RFC 3986 / AWS SigV4 URI component percent-encoding.
    /// Keeps A-Z, a-z, 0-9, '-', '_', '.', '~' unencoded, and optionally keeps '/'.
    public static func s3URIComponentEncode(_ string: String, encodeSlash: Bool) -> String {
        var result = ""
        result.reserveCapacity(string.utf8.count)
        for byte in string.utf8 {
            switch byte {
            case 0x41...0x5A, // A-Z
                 0x61...0x7A, // a-z
                 0x30...0x39, // 0-9
                 0x2D,        // -
                 0x5F,        // _
                 0x2E,        // .
                 0x7E:        // ~
                result.append(Character(UnicodeScalar(byte)))
            case 0x2F where !encodeSlash: // /
                result.append("/")
            default:
                result.append(String(format: "%%%02X", byte))
            }
        }
        return result
    }

    /// Computes lowercase hex-encoded SHA-256 hash of data.
    public static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Computes lowercase hex-encoded SHA-256 hash of a local file by streaming 256 KB chunks.
    public static func sha256Hex(fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 256 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Computes Base64-encoded MD5 hash (required by MinIO/Ceph RGW for DeleteObjects).
    public static func md5Base64(_ data: Data) -> String {
        let digest = Insecure.MD5.hash(data: data)
        return Data(digest).base64EncodedString()
    }

    /// Builds exact S3 URL and canonical URI/query components without URL.appendingPathComponent mangling.
    public static func buildRequestComponents(
        endpoint: String,
        bucket: String?,
        key: String?,
        queryItems: [(String, String)] = [],
        forcePathStyle: Bool
    ) throws -> RequestComponents {
        let trimmedEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let baseURL = URL(string: trimmedEndpoint),
              let scheme = baseURL.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let rawHost = baseURL.host,
              !rawHost.isEmpty
        else {
            throw S3Error.invalidEndpoint(endpoint)
        }

        let port = baseURL.port
        let isDefaultPort = (port == nil) || (scheme == "http" && port == 80) || (scheme == "https" && port == 443)
        let isIPAddress = Self.isIPAddressLiteral(rawHost)

        let effectivePathStyle = forcePathStyle || isIPAddress || (bucket == nil || bucket?.isEmpty == true)
        let targetHost: String
        if !effectivePathStyle, let bucket, !bucket.isEmpty {
            if rawHost.lowercased().hasPrefix("\(bucket.lowercased()).") {
                targetHost = rawHost
            } else {
                targetHost = "\(bucket).\(rawHost)"
            }
        } else {
            targetHost = rawHost
        }

        let formattedHost = targetHost.contains(":") && !targetHost.hasPrefix("[")
            ? "[\(targetHost)]"
            : targetHost
        let hostHeader: String
        if !isDefaultPort, let port {
            hostHeader = "\(formattedHost):\(port)"
        } else {
            hostHeader = formattedHost
        }

        // Normalize optional base path in endpoint (e.g. http://host/s3)
        var basePath = baseURL.path
        while basePath.hasSuffix("/") {
            basePath.removeLast()
        }

        var pathSegments: [String] = []
        if !basePath.isEmpty {
            let trimmedBase = basePath.hasPrefix("/") ? String(basePath.dropFirst()) : basePath
            if !trimmedBase.isEmpty {
                pathSegments.append(s3URIComponentEncode(trimmedBase, encodeSlash: false))
            }
        }

        if effectivePathStyle, let bucket, !bucket.isEmpty {
            pathSegments.append(s3URIComponentEncode(bucket, encodeSlash: true))
        }

        var trailingSlashForKey = false
        if let key, !key.isEmpty {
            let cleanedKey = key.hasPrefix("/") ? String(key.dropFirst()) : key
            if !cleanedKey.isEmpty {
                trailingSlashForKey = cleanedKey.hasSuffix("/")
                let keyWithoutTrailing = trailingSlashForKey ? String(cleanedKey.dropLast()) : cleanedKey
                if !keyWithoutTrailing.isEmpty {
                    pathSegments.append(s3URIComponentEncode(keyWithoutTrailing, encodeSlash: false))
                }
            }
        }

        var canonicalURI = "/" + pathSegments.joined(separator: "/")
        if trailingSlashForKey && !canonicalURI.hasSuffix("/") {
            canonicalURI.append("/")
        }

        let canonicalQueryString = buildCanonicalQueryString(queryItems)
        let querySuffix = canonicalQueryString.isEmpty ? "" : "?\(canonicalQueryString)"
        let fullURLString = "\(scheme)://\(hostHeader)\(canonicalURI)\(querySuffix)"

        guard let finalURL = URL(string: fullURLString) else {
            throw S3Error.invalidEndpoint("无法构造合法的请求 URL: \(fullURLString)")
        }

        return RequestComponents(
            url: finalURL,
            hostHeader: hostHeader,
            canonicalURI: canonicalURI,
            canonicalQueryString: canonicalQueryString
        )
    }

    /// Signs a URLRequest in place with AWS4-HMAC-SHA256 Authorization header.
    public static func signRequest(
        _ request: inout URLRequest,
        components: RequestComponents,
        accessKey: String,
        secretKey: String,
        region: String,
        payloadSHA256: String,
        sessionToken: String? = nil,
        date: Date = Date()
    ) {
        let amzDate = amzDateFormatter.string(from: date)
        let dateStamp = dateStampFormatter.string(from: date)
        let method = (request.httpMethod ?? "GET").uppercased()

        request.setValue(components.hostHeader, forHTTPHeaderField: "Host")
        request.setValue(amzDate, forHTTPHeaderField: "x-amz-date")
        request.setValue(payloadSHA256, forHTTPHeaderField: "x-amz-content-sha256")
        if let token = sessionToken?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty {
            request.setValue(token, forHTTPHeaderField: "x-amz-security-token")
        }

        // Collect headers to sign (always host, x-amz-content-sha256, x-amz-date, plus content-md5 / content-type / range if set)
        var headersToSign: [String: String] = [
            "host": components.hostHeader,
            "x-amz-content-sha256": payloadSHA256,
            "x-amz-date": amzDate
        ]

        if let existingHeaders = request.allHTTPHeaderFields {
            for (rawKey, rawValue) in existingHeaders {
                let lower = rawKey.lowercased()
                if lower == "content-md5" || lower == "content-type" || lower.hasPrefix("x-amz-") {
                    headersToSign[lower] = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }

        let sortedHeaderKeys = headersToSign.keys.sorted()
        let canonicalHeaders = sortedHeaderKeys
            .map { "\($0):\(headersToSign[$0] ?? "")\n" }
            .joined()
        let signedHeaders = sortedHeaderKeys.joined(separator: ";")

        let canonicalRequest = [
            method,
            components.canonicalURI,
            components.canonicalQueryString,
            canonicalHeaders,
            signedHeaders,
            payloadSHA256
        ].joined(separator: "\n")

        let credentialScope = "\(dateStamp)/\(region)/s3/aws4_request"
        let canonicalRequestHash = sha256Hex(Data(canonicalRequest.utf8))
        let stringToSign = [
            "AWS4-HMAC-SHA256",
            amzDate,
            credentialScope,
            canonicalRequestHash
        ].joined(separator: "\n")

        let signingKey = deriveSigningKey(secretKey: secretKey, dateStamp: dateStamp, region: region, service: "s3")
        let signature = hmacHex(key: signingKey, message: stringToSign)

        let authorization = "AWS4-HMAC-SHA256 Credential=\(accessKey)/\(credentialScope), SignedHeaders=\(signedHeaders), Signature=\(signature)"
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
    }

    /// Generates an AWS SigV4 presigned GET URL valid for `expiresIn` seconds (clamped to 60...604800).
    public static func presignURL(
        endpoint: String,
        bucket: String,
        key: String,
        accessKey: String,
        secretKey: String,
        region: String,
        forcePathStyle: Bool,
        expiresIn: Int,
        sessionToken: String? = nil,
        date: Date = Date()
    ) throws -> URL {
        let clampedExpires = min(604_800, max(60, expiresIn))
        let amzDate = amzDateFormatter.string(from: date)
        let dateStamp = dateStampFormatter.string(from: date)
        let credentialScope = "\(dateStamp)/\(region)/s3/aws4_request"

        let baseComponents = try buildRequestComponents(
            endpoint: endpoint,
            bucket: bucket,
            key: key,
            queryItems: [],
            forcePathStyle: forcePathStyle
        )

        var queryItems: [(String, String)] = [
            ("X-Amz-Algorithm", "AWS4-HMAC-SHA256"),
            ("X-Amz-Credential", "\(accessKey)/\(credentialScope)"),
            ("X-Amz-Date", amzDate),
            ("X-Amz-Expires", "\(clampedExpires)"),
            ("X-Amz-SignedHeaders", "host")
        ]
        if let token = sessionToken?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty {
            queryItems.append(("X-Amz-Security-Token", token))
        }

        let canonicalQuery = buildCanonicalQueryString(queryItems)
        let canonicalHeaders = "host:\(baseComponents.hostHeader)\n"
        let canonicalRequest = [
            "GET",
            baseComponents.canonicalURI,
            canonicalQuery,
            canonicalHeaders,
            "host",
            "UNSIGNED-PAYLOAD"
        ].joined(separator: "\n")

        let stringToSign = [
            "AWS4-HMAC-SHA256",
            amzDate,
            credentialScope,
            sha256Hex(Data(canonicalRequest.utf8))
        ].joined(separator: "\n")

        let signingKey = deriveSigningKey(secretKey: secretKey, dateStamp: dateStamp, region: region, service: "s3")
        let signature = hmacHex(key: signingKey, message: stringToSign)

        guard let scheme = baseComponents.url.scheme else {
            throw S3Error.invalidEndpoint(endpoint)
        }
        let fullURLString = "\(scheme)://\(baseComponents.hostHeader)\(baseComponents.canonicalURI)?\(canonicalQuery)&X-Amz-Signature=\(signature)"
        guard let url = URL(string: fullURLString) else {
            throw S3Error.invalidEndpoint("无法生成预签名 URL")
        }
        return url
    }

    // MARK: - Private Helpers

    public static func buildCanonicalQueryString(_ queryItems: [(String, String)]) -> String {
        guard !queryItems.isEmpty else { return "" }
        let encoded = queryItems.map { (k, v) -> (String, String) in
            (s3URIComponentEncode(k, encodeSlash: true), s3URIComponentEncode(v, encodeSlash: true))
        }
        let sorted = encoded.sorted { lhs, rhs in
            if lhs.0 == rhs.0 {
                return lhs.1 < rhs.1
            }
            return lhs.0 < rhs.0
        }
        return sorted.map { "\($0.0)=\($0.1)" }.joined(separator: "&")
    }

    private static func deriveSigningKey(
        secretKey: String,
        dateStamp: String,
        region: String,
        service: String
    ) -> SymmetricKey {
        let kSecret = SymmetricKey(data: Data("AWS4\(secretKey)".utf8))
        let kDate = hmacData(key: kSecret, message: dateStamp)
        let kRegion = hmacData(key: SymmetricKey(data: kDate), message: region)
        let kService = hmacData(key: SymmetricKey(data: kRegion), message: service)
        let kSigning = hmacData(key: SymmetricKey(data: kService), message: "aws4_request")
        return SymmetricKey(data: kSigning)
    }

    private static func hmacData(key: SymmetricKey, message: String) -> Data {
        let authCode = HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: key)
        return Data(authCode)
    }

    private static func hmacHex(key: SymmetricKey, message: String) -> String {
        let data = hmacData(key: key, message: message)
        return data.map { String(format: "%02x", $0) }.joined()
    }

    private static func isIPAddressLiteral(_ host: String) -> Bool {
        if host.contains(":") { return true } // IPv6
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard let num = Int(part), num >= 0 && num <= 255 else { return false }
            return true
        }
    }
}
