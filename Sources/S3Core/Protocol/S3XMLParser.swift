import Foundation

public struct S3ParsedError: Sendable {
    public let code: String
    public let message: String
    public let endpoint: String?
    public let region: String?
}

/// Parses S3 XML responses (`ListAllMyBucketsResult`, `ListBucketResult`, `DeleteResult`, `Error`).
public enum S3XMLParser {
    private static let isoFractionalFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoStandardFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let rfc1123Formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f
    }()

    public static func parseDate(_ value: String) -> Date? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return isoFractionalFormatter.date(from: trimmed)
            ?? isoStandardFormatter.date(from: trimmed)
            ?? rfc1123Formatter.date(from: trimmed)
    }

    public static func parseBuckets(_ data: Data) throws -> [S3Bucket] {
        let delegate = BucketsXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            let reason = parser.parserError?.localizedDescription ?? "Unknown XML error"
            throw S3Error.xmlParseError(reason)
        }
        return delegate.buckets
    }

    public static func parseListObjectsV2(_ data: Data, currentPrefix: String) throws -> ListObjectsPage {
        let delegate = ListObjectsXMLDelegate(currentPrefix: currentPrefix)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            let reason = parser.parserError?.localizedDescription ?? "Unknown XML error"
            throw S3Error.xmlParseError(reason)
        }
        return ListObjectsPage(
            folders: delegate.folders,
            files: delegate.files,
            isTruncated: delegate.isTruncated,
            nextContinuationToken: delegate.nextContinuationToken
        )
    }

    public static func parseDeleteResult(_ data: Data) throws -> [(key: String, code: String, message: String)] {
        if data.isEmpty { return [] }
        let delegate = DeleteResultXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            let reason = parser.parserError?.localizedDescription ?? "Unknown XML error"
            throw S3Error.xmlParseError(reason)
        }
        return delegate.errors
    }

    public static func parseError(_ data: Data) -> (code: String, message: String)? {
        guard let details = parseErrorDetails(data) else { return nil }
        return (details.code, details.message)
    }

    public static func parseErrorDetails(_ data: Data) -> S3ParsedError? {
        guard !data.isEmpty else { return nil }
        let delegate = ErrorXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse(),
              (!delegate.code.isEmpty || !delegate.message.isEmpty || !delegate.endpoint.isEmpty || !delegate.region.isEmpty) else {
            return nil
        }
        return S3ParsedError(
            code: delegate.code,
            message: delegate.message,
            endpoint: delegate.endpoint.isEmpty ? nil : delegate.endpoint,
            region: delegate.region.isEmpty ? nil : delegate.region
        )
    }

    public static func parseInitiateMultipartUpload(_ data: Data) throws -> String {
        let delegate = InitiateMultipartXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse(), !delegate.uploadId.isEmpty else {
            let reason = parser.parserError?.localizedDescription ?? "缺少 UploadId"
            throw S3Error.xmlParseError(reason)
        }
        return delegate.uploadId
    }

    /// Validates that an HTTP 2xx XML response contains the expected root element (and not an S3 `<Error>`).
    public static func validateExpectedRootElement(_ data: Data, expectedRootName: String) throws {
        guard !data.isEmpty else {
            throw S3Error.xmlParseError("服务端返回空响应，无法确认 \(expectedRootName) 是否成功")
        }
        let delegate = RootElementXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse(), let rootName = delegate.rootElementName, !rootName.isEmpty else {
            let reason = parser.parserError?.localizedDescription ?? "无效或截断的 XML 响应"
            throw S3Error.xmlParseError(reason)
        }
        if rootName == "Error" {
            throw S3Error.httpError(statusCode: 200, code: delegate.errorCode, message: delegate.errorMessage)
        }
        if rootName != expectedRootName {
            throw S3Error.xmlParseError("期望响应根元素 <\(expectedRootName)>，实际收到 <\(rootName)>")
        }
    }

    /// Escapes XML special characters for DeleteObjects request payload.
    public static func xmlEscape(_ text: String) -> String {
        var escaped = text.replacingOccurrences(of: "&", with: "&amp;")
        escaped = escaped.replacingOccurrences(of: "<", with: "&lt;")
        escaped = escaped.replacingOccurrences(of: ">", with: "&gt;")
        escaped = escaped.replacingOccurrences(of: "\"", with: "&quot;")
        escaped = escaped.replacingOccurrences(of: "'", with: "&apos;")
        return escaped
    }
}

// MARK: - XMLParser Delegates

private final class BucketsXMLDelegate: NSObject, XMLParserDelegate {
    var buckets: [S3Bucket] = []
    private var inBucket = false
    private var currentName = ""
    private var currentCreationDate: Date?
    private var characterBuffer = ""

    private func localName(_ elementName: String) -> String {
        elementName.split(separator: ":").last.map(String.init) ?? elementName
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        characterBuffer = ""
        if localName(elementName) == "Bucket" {
            inBucket = true
            currentName = ""
            currentCreationDate = nil
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        characterBuffer += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let text = characterBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if inBucket {
            switch localName(elementName) {
            case "Name":
                currentName = text
            case "CreationDate":
                currentCreationDate = S3XMLParser.parseDate(text)
            case "Bucket":
                if !currentName.isEmpty {
                    buckets.append(S3Bucket(name: currentName, creationDate: currentCreationDate))
                }
                inBucket = false
            default:
                break
            }
        }
        characterBuffer = ""
    }
}

private final class ListObjectsXMLDelegate: NSObject, XMLParserDelegate {
    let currentPrefix: String
    var folders: [S3ObjectItem] = []
    var files: [S3ObjectItem] = []
    var isTruncated = false
    var nextContinuationToken: String?

    private var seenFolderKeys: Set<String> = []
    private var inContents = false
    private var inCommonPrefixes = false
    private var encodingType = ""
    private var characterBuffer = ""

    private var itemKey = ""
    private var itemSize: Int64 = 0
    private var itemLastModified: Date?
    private var itemETag: String?
    private var itemStorageClass: String?

    init(currentPrefix: String) {
        self.currentPrefix = currentPrefix
    }

    private func localElementName(_ elementName: String) -> String {
        elementName.split(separator: ":").last.map(String.init) ?? elementName
    }

    private func cleanXMLKey(_ raw: String) -> String {
        var value = raw
        if value.contains("\n") || value.contains("\r") {
            value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if encodingType == "url" {
            let plusDecoded = value.replacingOccurrences(of: "+", with: " ")
            value = plusDecoded.removingPercentEncoding ?? plusDecoded
        }
        return value
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        characterBuffer = ""
        switch localElementName(elementName) {
        case "Contents":
            inContents = true
            itemKey = ""
            itemSize = 0
            itemLastModified = nil
            itemETag = nil
            itemStorageClass = nil
        case "CommonPrefixes":
            inCommonPrefixes = true
            itemKey = ""
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        characterBuffer += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let localName = localElementName(elementName)
        let rawText = characterBuffer
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)

        if inContents {
            switch localName {
            case "Key":
                itemKey = cleanXMLKey(rawText)
            case "Size":
                itemSize = Int64(trimmed) ?? 0
            case "LastModified":
                itemLastModified = S3XMLParser.parseDate(trimmed)
            case "ETag":
                itemETag = trimmed.replacingOccurrences(of: "\"", with: "")
            case "StorageClass":
                itemStorageClass = trimmed
            case "Contents":
                inContents = false
                if !itemKey.isEmpty && itemKey != currentPrefix {
                    // Some S3 servers return folder markers inside Contents instead of/in addition to CommonPrefixes
                    if itemKey.hasSuffix("/") && itemSize == 0 {
                        appendFolderIfNeeded(fullKey: itemKey)
                    } else {
                        let displayName = relativeName(for: itemKey, stripTrailingSlash: false)
                        files.append(S3ObjectItem(
                            key: itemKey,
                            name: displayName,
                            isFolder: false,
                            size: itemSize,
                            lastModified: itemLastModified,
                            etag: itemETag,
                            storageClass: itemStorageClass
                        ))
                    }
                }
            default:
                break
            }
        } else if inCommonPrefixes {
            switch localName {
            case "Prefix":
                var folderKey = cleanXMLKey(rawText)
                if !folderKey.isEmpty {
                    if !folderKey.hasSuffix("/") {
                        folderKey.append("/")
                    }
                    if folderKey != currentPrefix {
                        appendFolderIfNeeded(fullKey: folderKey)
                    }
                }
            case "CommonPrefixes":
                inCommonPrefixes = false
            default:
                break
            }
        } else {
            switch localName {
            case "EncodingType":
                encodingType = trimmed.lowercased()
            case "IsTruncated":
                isTruncated = (trimmed.lowercased() == "true")
            case "NextContinuationToken":
                nextContinuationToken = trimmed.isEmpty ? nil : trimmed
            case "NextMarker":
                if nextContinuationToken == nil && !trimmed.isEmpty {
                    nextContinuationToken = cleanXMLKey(trimmed)
                }
            default:
                break
            }
        }

        characterBuffer = ""
    }

    private func appendFolderIfNeeded(fullKey: String) {
        guard !seenFolderKeys.contains(fullKey) else { return }
        seenFolderKeys.insert(fullKey)
        let displayName = relativeName(for: fullKey, stripTrailingSlash: true)
        guard !displayName.isEmpty else { return }
        folders.append(S3ObjectItem(
            key: fullKey,
            name: displayName,
            isFolder: true,
            size: 0,
            lastModified: nil,
            etag: nil,
            storageClass: nil
        ))
    }

    private func relativeName(for fullKey: String, stripTrailingSlash: Bool) -> String {
        if fullKey == "/" && currentPrefix.isEmpty {
            return "/"
        }
        var rel = fullKey
        if !currentPrefix.isEmpty && rel.hasPrefix(currentPrefix) {
            rel = String(rel.dropFirst(currentPrefix.count))
        }
        if stripTrailingSlash && rel.hasSuffix("/") {
            rel.removeLast()
        }
        return rel
    }
}

private final class DeleteResultXMLDelegate: NSObject, XMLParserDelegate {
    var errors: [(key: String, code: String, message: String)] = []
    private var inError = false
    private var characterBuffer = ""
    private var errKey = ""
    private var errCode = ""
    private var errMessage = ""

    private func localName(_ elementName: String) -> String {
        elementName.split(separator: ":").last.map(String.init) ?? elementName
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        characterBuffer = ""
        if localName(elementName) == "Error" {
            inError = true
            errKey = ""
            errCode = ""
            errMessage = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        characterBuffer += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let text = characterBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if inError {
            switch localName(elementName) {
            case "Key":
                errKey = text
            case "Code":
                errCode = text
            case "Message":
                errMessage = text
            case "Error":
                inError = false
                errors.append((key: errKey, code: errCode, message: errMessage))
            default:
                break
            }
        }
        characterBuffer = ""
    }
}

private final class ErrorXMLDelegate: NSObject, XMLParserDelegate {
    var code = ""
    var message = ""
    var endpoint = ""
    var region = ""
    private var characterBuffer = ""

    private func localName(_ elementName: String) -> String {
        elementName.split(separator: ":").last.map(String.init) ?? elementName
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        characterBuffer = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        characterBuffer += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let text = characterBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        switch localName(elementName) {
        case "Code":
            if code.isEmpty { code = text }
        case "Message":
            if message.isEmpty { message = text }
        case "Endpoint":
            if endpoint.isEmpty { endpoint = text }
        case "Region":
            if region.isEmpty { region = text }
        default:
            break
        }
        characterBuffer = ""
    }
}

private final class RootElementXMLDelegate: NSObject, XMLParserDelegate {
    var rootElementName: String?
    var errorCode = ""
    var errorMessage = ""
    private var depth = 0
    private var characterBuffer = ""

    private func localElementName(_ elementName: String) -> String {
        elementName.split(separator: ":").last.map(String.init) ?? elementName
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let localName = localElementName(elementName)
        if depth == 0 && rootElementName == nil {
            rootElementName = localName
        }
        depth += 1
        characterBuffer = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        characterBuffer += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let localName = localElementName(elementName)
        let text = characterBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if rootElementName == "Error" {
            if localName == "Code", errorCode.isEmpty {
                errorCode = text
            } else if localName == "Message", errorMessage.isEmpty {
                errorMessage = text
            }
        }
        depth = max(0, depth - 1)
        characterBuffer = ""
    }
}

private final class InitiateMultipartXMLDelegate: NSObject, XMLParserDelegate {
    var uploadId = ""
    private var characterBuffer = ""

    private func localName(_ elementName: String) -> String {
        elementName.split(separator: ":").last.map(String.init) ?? elementName
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        characterBuffer = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        characterBuffer += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let text = characterBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if localName(elementName) == "UploadId", uploadId.isEmpty {
            uploadId = text
        }
        characterBuffer = ""
    }
}
