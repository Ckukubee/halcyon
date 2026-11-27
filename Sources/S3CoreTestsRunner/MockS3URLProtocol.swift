import Foundation
import S3Core

/// In-memory mock S3 server implemented as a `URLProtocol` for offline deterministic tests.
/// Simulates MinIO/Ceph RGW behavior including custom ports, Content-MD5 requirement on DeleteObjects,
/// restricted ListBuckets 403, Range 206 partial content, and ListObjectsV2 pagination.
final class MockS3URLProtocol: URLProtocol, @unchecked Sendable {
    struct StoredObject {
        var data: Data
        var contentType: String
        var lastModified: Date
        var etag: String
        var userMetadata: [String: String]
    }

    final class Store: @unchecked Sendable {
        struct MultipartSession {
            let host: String
            let bucket: String
            let key: String
            let contentType: String
            var parts: [Int: Data] = [:]
        }

        private let lock = NSLock()
        // endpointKey (host:port) -> bucketName -> objectKey -> StoredObject
        private var bucketsByHost: [String: [String: [String: StoredObject]]] = [:]
        private var multipartSessions: [String: MultipartSession] = [:]
        private var forbiddenListBucketsAccessKeys: Set<String> = []
        private var forbiddenDeleteKeys: Set<String> = []
        private var nextCopyResponseOverride: (statusCode: Int, xml: String)? = nil
        private var failNextListPrefix: String? = nil
        private var delayMillisForBucketList: [String: UInt64] = [:]
        private var onFirstPartUploadHandler: (@Sendable () -> Void)? = nil
        private var bucketRegionRedirects: [String: (expectedRegion: String, redirectEndpoint: String)] = [:]
        private var virtualHostBaseDomains: Set<String> = []
        private var rejectBatchDeleteNotImplemented: Bool = false
        public private(set) var recordedRequests: [(method: String, url: String, headers: [String: String])] = []

        func reset() {
            lock.lock()
            bucketsByHost.removeAll()
            multipartSessions.removeAll()
            forbiddenListBucketsAccessKeys.removeAll()
            forbiddenDeleteKeys.removeAll()
            nextCopyResponseOverride = nil
            failNextListPrefix = nil
            delayMillisForBucketList.removeAll()
            onFirstPartUploadHandler = nil
            bucketRegionRedirects.removeAll()
            virtualHostBaseDomains.removeAll()
            rejectBatchDeleteNotImplemented = false
            recordedRequests.removeAll()
            lock.unlock()
        }

        func setBucketRegionRedirect(bucket: String, expectedRegion: String, redirectEndpoint: String) {
            lock.lock()
            bucketRegionRedirects[bucket] = (expectedRegion, redirectEndpoint)
            lock.unlock()
        }

        func bucketRegionRedirect(bucket: String) -> (expectedRegion: String, redirectEndpoint: String)? {
            lock.lock()
            let rule = bucketRegionRedirects[bucket]
            lock.unlock()
            return rule
        }

        func registerVirtualHostBaseDomain(_ baseDomain: String) {
            lock.lock()
            virtualHostBaseDomains.insert(baseDomain.lowercased())
            lock.unlock()
        }

        func resolveVirtualHostedBucket(host: String) -> (bucket: String, baseHost: String)? {
            let lower = host.lowercased()
            lock.lock()
            let domains = virtualHostBaseDomains
            lock.unlock()
            for base in domains where lower.hasSuffix(".\(base)") {
                let bucketPart = String(lower.dropLast(base.count + 1))
                if !bucketPart.isEmpty {
                    return (bucketPart, base)
                }
            }
            return nil
        }

        func setRejectBatchDeleteNotImplemented(_ enabled: Bool) {
            lock.lock()
            rejectBatchDeleteNotImplemented = enabled
            lock.unlock()
        }

        func shouldRejectBatchDeleteWithNotImplemented() -> Bool {
            lock.lock()
            let res = rejectBatchDeleteNotImplemented
            lock.unlock()
            return res
        }

        func allTencentCOSBucketNames() -> [String] {
            lock.lock()
            var names: [String] = []
            for (h, buckets) in bucketsByHost where h.contains(".myqcloud.com") {
                names.append(contentsOf: buckets.keys)
            }
            lock.unlock()
            return Array(Set(names)).sorted()
        }

        func setForbiddenDeleteKeys(_ keys: Set<String>) {
            lock.lock()
            forbiddenDeleteKeys = keys
            lock.unlock()
        }

        func isDeleteForbidden(key: String) -> Bool {
            lock.lock()
            let res = forbiddenDeleteKeys.contains(key)
            lock.unlock()
            return res
        }

        func setNextCopyResponseOverride(statusCode: Int, xml: String) {
            lock.lock()
            nextCopyResponseOverride = (statusCode, xml)
            lock.unlock()
        }

        func consumeNextCopyResponseOverride() -> (statusCode: Int, xml: String)? {
            lock.lock()
            let v = nextCopyResponseOverride
            nextCopyResponseOverride = nil
            lock.unlock()
            return v
        }

        func setFailNextListPrefix(_ prefix: String?) {
            lock.lock()
            failNextListPrefix = prefix
            lock.unlock()
        }

        func consumeFailListPrefixIfMatches(_ prefix: String) -> Bool {
            lock.lock()
            let matched = (failNextListPrefix == prefix)
            if matched { failNextListPrefix = nil }
            lock.unlock()
            return matched
        }

        func setDelayMillisForBucketList(bucket: String, millis: UInt64) {
            lock.lock()
            delayMillisForBucketList[bucket] = millis
            lock.unlock()
        }

        func delayMillisForBucketList(bucket: String) -> UInt64 {
            lock.lock()
            let ms = delayMillisForBucketList[bucket] ?? 0
            lock.unlock()
            return ms
        }

        func setOnFirstPartUpload(_ handler: (@Sendable () -> Void)?) {
            lock.lock()
            onFirstPartUploadHandler = handler
            lock.unlock()
        }

        func consumeFirstPartUploadHandler() -> (@Sendable () -> Void)? {
            lock.lock()
            let h = onFirstPartUploadHandler
            onFirstPartUploadHandler = nil
            lock.unlock()
            return h
        }

        var activeMultipartUploadCount: Int {
            lock.lock()
            let count = multipartSessions.count
            lock.unlock()
            return count
        }

        func createMultipart(host: String, bucket: String, key: String, contentType: String) -> String {
            let uploadId = "up-\(UUID().uuidString)"
            lock.lock()
            multipartSessions[uploadId] = MultipartSession(host: host, bucket: bucket, key: key, contentType: contentType)
            lock.unlock()
            return uploadId
        }

        func putMultipartPart(uploadId: String, partNumber: Int, data: Data) -> String? {
            lock.lock()
            guard var session = multipartSessions[uploadId] else {
                lock.unlock()
                return nil
            }
            session.parts[partNumber] = data
            multipartSessions[uploadId] = session
            lock.unlock()
            return AWSV4Signer.sha256Hex(data).prefix(16).description
        }

        func completeMultipart(uploadId: String) -> Bool {
            lock.lock()
            guard let session = multipartSessions.removeValue(forKey: uploadId) else {
                lock.unlock()
                return false
            }
            var combined = Data()
            for partNum in session.parts.keys.sorted() {
                if let chunk = session.parts[partNum] {
                    combined.append(chunk)
                }
            }
            var hostBuckets = bucketsByHost[session.host] ?? [:]
            var objects = hostBuckets[session.bucket] ?? [:]
            objects[session.key] = StoredObject(
                data: combined,
                contentType: session.contentType,
                lastModified: Date(),
                etag: AWSV4Signer.sha256Hex(combined).prefix(32).description,
                userMetadata: [:]
            )
            hostBuckets[session.bucket] = objects
            bucketsByHost[session.host] = hostBuckets
            lock.unlock()
            return true
        }

        func abortMultipart(uploadId: String) -> Bool {
            lock.lock()
            let removed = multipartSessions.removeValue(forKey: uploadId) != nil
            lock.unlock()
            return removed
        }

        func setForbidListBuckets(accessKey: String) {
            lock.lock()
            forbiddenListBucketsAccessKeys.insert(accessKey)
            lock.unlock()
        }

        func ensureBucket(host: String, bucket: String) {
            lock.lock()
            var hostBuckets = bucketsByHost[host] ?? [:]
            if hostBuckets[bucket] == nil {
                hostBuckets[bucket] = [:]
            }
            bucketsByHost[host] = hostBuckets
            lock.unlock()
        }

        func putObject(host: String, bucket: String, key: String, object: StoredObject) {
            lock.lock()
            var hostBuckets = bucketsByHost[host] ?? [:]
            var objects = hostBuckets[bucket] ?? [:]
            objects[key] = object
            hostBuckets[bucket] = objects
            bucketsByHost[host] = hostBuckets
            lock.unlock()
        }

        func getObject(host: String, bucket: String, key: String) -> StoredObject? {
            lock.lock()
            let obj = bucketsByHost[host]?[bucket]?[key]
            lock.unlock()
            return obj
        }

        func deleteObject(host: String, bucket: String, key: String) {
            lock.lock()
            bucketsByHost[host]?[bucket]?.removeValue(forKey: key)
            lock.unlock()
        }

        func bucketNames(host: String) -> [String] {
            lock.lock()
            let names = (bucketsByHost[host]?.keys.sorted()) ?? []
            lock.unlock()
            return names
        }

        func listAllObjects(host: String, bucket: String) -> [(String, StoredObject)]? {
            lock.lock()
            guard let objs = bucketsByHost[host]?[bucket] else {
                lock.unlock()
                return nil
            }
            let sorted = objs.sorted { $0.key < $1.key }
            lock.unlock()
            return sorted
        }

        func isListBucketsForbidden(accessKey: String) -> Bool {
            lock.lock()
            let res = forbiddenListBucketsAccessKeys.contains(accessKey)
            lock.unlock()
            return res
        }

        func recordRequest(method: String, url: String, headers: [String: String]) {
            lock.lock()
            recordedRequests.append((method, url, headers))
            lock.unlock()
        }
    }

    static let sharedStore = Store()

    override class func canInit(with request: URLRequest) -> Bool {
        guard let scheme = request.url?.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url, let host = url.host else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        let hostKey = url.port.map { "\(host):\($0)" } ?? host
        let method = (request.httpMethod ?? "GET").uppercased()
        let headers = request.allHTTPHeaderFields ?? [:]
        let bodyData = readRequestBody(request)

        Self.sharedStore.recordRequest(method: method, url: url.absoluteString, headers: headers)

        // Verify Authorization header is AWS4-HMAC-SHA256
        guard let auth = headers["Authorization"], auth.hasPrefix("AWS4-HMAC-SHA256 ") else {
            respondXML(statusCode: 403, xml: errorXML(code: "AccessDenied", message: "Missing SigV4 Authorization"))
            return
        }

        let accessKey = extractAccessKey(from: auth)
        let signedRegion = extractRegion(from: auth)
        // Verify Host header includes custom port when present
        if let port = url.port {
            let expectedHost = "\(host):\(port)"
            if headers["Host"] != expectedHost {
                respondXML(statusCode: 403, xml: errorXML(code: "SignatureDoesNotMatch", message: "Host header mismatch: expected \(expectedHost), got \(headers["Host"] ?? "nil")"))
                return
            }
        }

        let queryDict = parseQuery(url.query)

        // Parse virtual-hosted style vs path-style preserving trailing slash
        let rawPercentPath = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? url.path
        let rawPath = rawPercentPath.removingPercentEncoding ?? url.path
        let trimmedPath = rawPath.hasPrefix("/") ? String(rawPath.dropFirst()) : rawPath

        let virtualMatch = Self.sharedStore.resolveVirtualHostedBucket(host: host)
        let effectiveHostKey: String
        if let virtualMatch {
            effectiveHostKey = url.port.map { "\(virtualMatch.baseHost):\($0)" } ?? virtualMatch.baseHost
        } else {
            effectiveHostKey = hostKey
        }

        // 1. ListBuckets: GET /
        if trimmedPath.isEmpty && virtualMatch == nil && method == "GET" {
            if Self.sharedStore.isListBucketsForbidden(accessKey: accessKey) {
                respondXML(statusCode: 403, xml: errorXML(code: "AccessDenied", message: "User is not authorized to perform s3:ListAllMyBuckets"))
                return
            }
            let names: [String]
            if host.lowercased() == "service.cos.myqcloud.com" {
                names = Self.sharedStore.allTencentCOSBucketNames()
            } else {
                names = Self.sharedStore.bucketNames(host: effectiveHostKey)
            }
            var xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <ListAllMyBucketsResult>
              <Owner><ID>owner</ID><DisplayName>mock</DisplayName></Owner>
              <Buckets>
            """
            for name in names {
                xml += "<Bucket><Name>\(S3XMLParser.xmlEscape(name))</Name><CreationDate>2026-01-01T00:00:00.000Z</CreationDate></Bucket>"
            }
            xml += "</Buckets></ListAllMyBucketsResult>"
            respondXML(statusCode: 200, xml: xml)
            return
        }

        // Split bucket and object key from either virtual-hosted host or path-style URI
        let bucket: String
        let objectKey: String
        if let virtualMatch {
            bucket = virtualMatch.bucket
            objectKey = trimmedPath
        } else if let firstSlash = trimmedPath.firstIndex(of: "/") {
            bucket = String(trimmedPath[..<firstSlash])
            objectKey = String(trimmedPath[trimmedPath.index(after: firstSlash)...])
        } else {
            bucket = trimmedPath
            objectKey = ""
        }

        // Simulate AWS / public cloud cross-region 301 PermanentRedirect when signed region != bucket's actual region
        if let redirectRule = Self.sharedStore.bucketRegionRedirect(bucket: bucket),
           signedRegion != redirectRule.expectedRegion {
            let redirectXML = "<Error><Code>PermanentRedirect</Code><Message>The bucket you are attempting to access must be addressed using the specified endpoint.</Message><Bucket>\(S3XMLParser.xmlEscape(bucket))</Bucket><Endpoint>\(S3XMLParser.xmlEscape(redirectRule.redirectEndpoint))</Endpoint><Region>\(S3XMLParser.xmlEscape(redirectRule.expectedRegion))</Region></Error>"
            let redirectData = Data(redirectXML.utf8)
            respondData(
                statusCode: 301,
                data: redirectData,
                headers: [
                    "Content-Type": "application/xml",
                    "Content-Length": "\(redirectData.count)",
                    "x-amz-bucket-region": redirectRule.expectedRegion
                ]
            )
            return
        }

        // 2. DeleteObjects: POST /<bucket>?delete=
        if method == "POST" && queryDict["delete"] != nil {
            if Self.sharedStore.shouldRejectBatchDeleteWithNotImplemented() {
                respondXML(statusCode: 501, xml: errorXML(code: "NotImplemented", message: "Batch delete is not implemented on this provider"))
                return
            }
            let expectedMD5 = AWSV4Signer.md5Base64(bodyData)
            if headers["Content-MD5"] != expectedMD5 {
                respondXML(statusCode: 400, xml: errorXML(code: "MissingContentMD5", message: "Missing or invalid Content-MD5 header"))
                return
            }
            let keysToDelete = parseKeysFromDeleteXML(bodyData)
            var resultXML = "<DeleteResult>"
            for k in keysToDelete {
                if Self.sharedStore.isDeleteForbidden(key: k) {
                    resultXML += "<Error><Key>\(S3XMLParser.xmlEscape(k))</Key><Code>AccessDenied</Code><Message>Access Denied</Message></Error>"
                } else {
                    Self.sharedStore.deleteObject(host: effectiveHostKey, bucket: bucket, key: k)
                    resultXML += "<Deleted><Key>\(S3XMLParser.xmlEscape(k))</Key></Deleted>"
                }
            }
            resultXML += "</DeleteResult>"
            respondXML(statusCode: 200, xml: resultXML)
            return
        }

        // 2b. Single-object DELETE /<bucket>/<key>
        if method == "DELETE" && !objectKey.isEmpty && queryDict["uploadId"] == nil {
            if Self.sharedStore.isDeleteForbidden(key: objectKey) {
                respondXML(statusCode: 403, xml: errorXML(code: "AccessDenied", message: "Access Denied"))
                return
            }
            Self.sharedStore.deleteObject(host: effectiveHostKey, bucket: bucket, key: objectKey)
            respondData(statusCode: 204, data: Data(), headers: [:])
            return
        }

        // 3. ListObjectsV2: GET /<bucket>?list-type=2
        if method == "GET" && objectKey.isEmpty && queryDict["list-type"] == "2" {
            let delayMs = Self.sharedStore.delayMillisForBucketList(bucket: bucket)
            if delayMs > 0 {
                Thread.sleep(forTimeInterval: Double(delayMs) / 1000.0)
            }
            let prefix = queryDict["prefix"] ?? ""
            if Self.sharedStore.consumeFailListPrefixIfMatches(prefix) {
                respondXML(statusCode: 500, xml: errorXML(code: "InternalError", message: "Simulated transient list error"))
                return
            }
            guard let allObjects = Self.sharedStore.listAllObjects(host: effectiveHostKey, bucket: bucket) else {
                respondXML(statusCode: 404, xml: errorXML(code: "NoSuchBucket", message: "The specified bucket does not exist"))
                return
            }
            let useURLEncoding = (queryDict["encoding-type"]?.lowercased() == "url")
            func encodeValueIfNeeded(_ raw: String) -> String {
                useURLEncoding ? AWSV4Signer.s3URIComponentEncode(raw, encodeSlash: false) : raw
            }
            let delimiter = queryDict["delimiter"] ?? ""
            let maxKeys = Int(queryDict["max-keys"] ?? "500") ?? 500
            let startToken = Int(queryDict["continuation-token"] ?? "0") ?? 0

            let matching = allObjects.filter { $0.0.hasPrefix(prefix) }

            var commonPrefixes: [String] = []
            var seenPrefixes: Set<String> = []
            var fileEntries: [(String, StoredObject)] = []

            if !delimiter.isEmpty {
                for (key, obj) in matching {
                    if key == prefix { continue }
                    let rest = String(key.dropFirst(prefix.count))
                    if let delimIndex = rest.range(of: delimiter) {
                        let folderPrefix = prefix + String(rest[..<delimIndex.upperBound])
                        if !seenPrefixes.contains(folderPrefix) {
                            seenPrefixes.insert(folderPrefix)
                            commonPrefixes.append(folderPrefix)
                        }
                    } else {
                        fileEntries.append((key, obj))
                    }
                }
            } else {
                fileEntries = matching
            }

            // Combine entries for deterministic pagination across files & folders
            enum Entry {
                case folder(String)
                case file(String, StoredObject)
            }
            var combined: [Entry] = commonPrefixes.sorted().map { .folder($0) }
            combined.append(contentsOf: fileEntries.map { .file($0.0, $0.1) })

            let safeStart = min(startToken, combined.count)
            let end = min(safeStart + maxKeys, combined.count)
            let slice = combined[safeStart..<end]
            let isTruncated = end < combined.count
            let nextToken = isTruncated ? "\(end)" : nil

            var xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <ListBucketResult>
              <Name>\(S3XMLParser.xmlEscape(bucket))</Name>
              <Prefix>\(S3XMLParser.xmlEscape(encodeValueIfNeeded(prefix)))</Prefix>
              <IsTruncated>\(isTruncated ? "true" : "false")</IsTruncated>
            """
            if useURLEncoding {
                xml += "<EncodingType>url</EncodingType>"
            }
            if let nextToken {
                xml += "<NextContinuationToken>\(nextToken)</NextContinuationToken>"
            }
            for item in slice {
                switch item {
                case .folder(let p):
                    xml += "<CommonPrefixes><Prefix>\(S3XMLParser.xmlEscape(encodeValueIfNeeded(p)))</Prefix></CommonPrefixes>"
                case .file(let k, let obj):
                    xml += """
                    <Contents>
                      <Key>\(S3XMLParser.xmlEscape(encodeValueIfNeeded(k)))</Key>
                      <LastModified>2026-11-26T06:00:00.000Z</LastModified>
                      <ETag>"\(obj.etag)"</ETag>
                      <Size>\(obj.data.count)</Size>
                      <StorageClass>STANDARD</StorageClass>
                    </Contents>
                    """
                }
            }
            xml += "</ListBucketResult>"
            respondXML(statusCode: 200, xml: xml)
            return
        }

        // 4. Multipart Upload lifecycle & PutObject / CopyObject / CreateFolder
        if method == "POST" && !objectKey.isEmpty && queryDict["uploads"] != nil {
            Self.sharedStore.ensureBucket(host: effectiveHostKey, bucket: bucket)
            let contentType = headers["Content-Type"] ?? "application/octet-stream"
            let uploadId = Self.sharedStore.createMultipart(host: effectiveHostKey, bucket: bucket, key: objectKey, contentType: contentType)
            let xml = "<InitiateMultipartUploadResult><Bucket>\(S3XMLParser.xmlEscape(bucket))</Bucket><Key>\(S3XMLParser.xmlEscape(objectKey))</Key><UploadId>\(uploadId)</UploadId></InitiateMultipartUploadResult>"
            respondXML(statusCode: 200, xml: xml)
            return
        }

        if method == "PUT" && !objectKey.isEmpty,
           let partStr = queryDict["partNumber"],
           let partNumber = Int(partStr),
           let uploadId = queryDict["uploadId"] {
            if let handler = Self.sharedStore.consumeFirstPartUploadHandler() {
                handler()
            }
            guard let etag = Self.sharedStore.putMultipartPart(uploadId: uploadId, partNumber: partNumber, data: bodyData) else {
                respondXML(statusCode: 404, xml: errorXML(code: "NoSuchUpload", message: "UploadId not found"))
                return
            }
            respondData(statusCode: 200, data: Data(), headers: ["ETag": "\"\(etag)\""])
            return
        }

        if method == "POST" && !objectKey.isEmpty, let uploadId = queryDict["uploadId"] {
            guard Self.sharedStore.completeMultipart(uploadId: uploadId) else {
                respondXML(statusCode: 404, xml: errorXML(code: "NoSuchUpload", message: "UploadId not found"))
                return
            }
            respondXML(statusCode: 200, xml: "<CompleteMultipartUploadResult><Bucket>\(S3XMLParser.xmlEscape(bucket))</Bucket><Key>\(S3XMLParser.xmlEscape(objectKey))</Key></CompleteMultipartUploadResult>")
            return
        }

        if method == "DELETE" && !objectKey.isEmpty, let uploadId = queryDict["uploadId"] {
            _ = Self.sharedStore.abortMultipart(uploadId: uploadId)
            respondData(statusCode: 204, data: Data(), headers: [:])
            return
        }

        if method == "PUT" && !objectKey.isEmpty {
            if let copySource = headers["x-amz-copy-source"] {
                if let overrideResp = Self.sharedStore.consumeNextCopyResponseOverride() {
                    respondXML(statusCode: overrideResp.statusCode, xml: overrideResp.xml)
                    return
                }
                let decodedCopy = copySource.removingPercentEncoding ?? copySource
                let stripped = decodedCopy.hasPrefix("/") ? String(decodedCopy.dropFirst()) : decodedCopy
                guard let slash = stripped.firstIndex(of: "/") else {
                    respondXML(statusCode: 400, xml: errorXML(code: "InvalidArgument", message: "Bad x-amz-copy-source"))
                    return
                }
                let srcBucket = String(stripped[..<slash])
                let srcKey = String(stripped[stripped.index(after: slash)...])
                guard let srcObj = Self.sharedStore.getObject(host: effectiveHostKey, bucket: srcBucket, key: srcKey) else {
                    respondXML(statusCode: 404, xml: errorXML(code: "NoSuchKey", message: "Source key not found: \(srcKey)"))
                    return
                }
                Self.sharedStore.ensureBucket(host: effectiveHostKey, bucket: bucket)
                let copied = StoredObject(
                    data: srcObj.data,
                    contentType: srcObj.contentType,
                    lastModified: Date(),
                    etag: srcObj.etag,
                    userMetadata: srcObj.userMetadata
                )
                Self.sharedStore.putObject(host: effectiveHostKey, bucket: bucket, key: objectKey, object: copied)
                respondXML(statusCode: 200, xml: "<CopyObjectResult><ETag>\"\(copied.etag)\"</ETag></CopyObjectResult>")
                return
            }

            Self.sharedStore.ensureBucket(host: effectiveHostKey, bucket: bucket)
            let contentType = headers["Content-Type"] ?? "application/octet-stream"
            var userMeta: [String: String] = [:]
            for (k, v) in headers where k.lowercased().hasPrefix("x-amz-meta-") {
                let name = String(k.lowercased().dropFirst("x-amz-meta-".count))
                userMeta[name] = v
            }
            let obj = StoredObject(
                data: bodyData,
                contentType: contentType,
                lastModified: Date(),
                etag: AWSV4Signer.sha256Hex(bodyData).prefix(32).description,
                userMetadata: userMeta
            )
            Self.sharedStore.putObject(host: effectiveHostKey, bucket: bucket, key: objectKey, object: obj)
            respondData(statusCode: 200, data: Data(), headers: ["ETag": "\"\(obj.etag)\""])
            return
        }

        // 5. HeadObject & GetObject
        if (method == "HEAD" || method == "GET") && !objectKey.isEmpty {
            guard let obj = Self.sharedStore.getObject(host: effectiveHostKey, bucket: bucket, key: objectKey) else {
                respondXML(statusCode: 404, xml: errorXML(code: "NoSuchKey", message: "The specified key does not exist."))
                return
            }

            var respHeaders: [String: String] = [
                "Content-Type": obj.contentType,
                "ETag": "\"\(obj.etag)\"",
                "Last-Modified": "Thu, 26 Nov 2026 06:00:00 GMT"
            ]
            for (k, v) in obj.userMetadata {
                respHeaders["x-amz-meta-\(k)"] = v
            }

            if method == "HEAD" {
                respHeaders["Content-Length"] = "\(obj.data.count)"
                respondData(statusCode: 200, data: Data(), headers: respHeaders)
                return
            }

            if let rangeHeader = headers["Range"], rangeHeader.hasPrefix("bytes=") {
                let rangeSpec = String(rangeHeader.dropFirst("bytes=".count))
                let bounds = rangeSpec.split(separator: "-")
                if bounds.count == 2,
                   let start = Int(bounds[0]),
                   let end = Int(bounds[1]),
                   start <= end,
                   start < obj.data.count {
                    let clampedEnd = min(end, obj.data.count - 1)
                    let slice = obj.data[start...clampedEnd]
                    respHeaders["Content-Length"] = "\(slice.count)"
                    respHeaders["Content-Range"] = "bytes \(start)-\(clampedEnd)/\(obj.data.count)"
                    respondData(statusCode: 206, data: Data(slice), headers: respHeaders)
                    return
                }
            }

            respHeaders["Content-Length"] = "\(obj.data.count)"
            respondData(statusCode: 200, data: obj.data, headers: respHeaders)
            return
        }

        respondXML(statusCode: 400, xml: errorXML(code: "InvalidRequest", message: "Unsupported mock S3 operation"))
    }

    override func stopLoading() {}

    // MARK: - Helpers

    private func respondXML(statusCode: Int, xml: String) {
        let data = Data(xml.utf8)
        respondData(statusCode: statusCode, data: data, headers: [
            "Content-Type": "application/xml",
            "Content-Length": "\(data.count)"
        ])
    }

    private func respondData(statusCode: Int, data: Data, headers: [String: String]) {
        guard let url = request.url,
              let response = HTTPURLResponse(
                  url: url,
                  statusCode: statusCode,
                  httpVersion: "HTTP/1.1",
                  headerFields: headers
              )
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !data.isEmpty {
            client?.urlProtocol(self, didLoad: data)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    private func errorXML(code: String, message: String) -> String {
        "<Error><Code>\(S3XMLParser.xmlEscape(code))</Code><Message>\(S3XMLParser.xmlEscape(message))</Message></Error>"
    }

    private func readRequestBody(_ request: URLRequest) -> Data {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 64 * 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let readCount = stream.read(buffer, maxLength: bufferSize)
            if readCount > 0 {
                data.append(buffer, count: readCount)
            } else {
                break
            }
        }
        return data
    }

    private func extractAccessKey(from authHeader: String) -> String {
        guard let credRange = authHeader.range(of: "Credential=") else { return "" }
        let after = authHeader[credRange.upperBound...]
        if let slash = after.firstIndex(of: "/") {
            return String(after[..<slash])
        }
        return ""
    }

    private func extractRegion(from authHeader: String) -> String {
        guard let credRange = authHeader.range(of: "Credential=") else { return "" }
        let after = authHeader[credRange.upperBound...]
        let parts = after.split(separator: "/")
        guard parts.count >= 3 else { return "" }
        return String(parts[2])
    }

    private func parseQuery(_ query: String?) -> [String: String] {
        guard let query, !query.isEmpty else { return [:] }
        var dict: [String: String] = [:]
        for pair in query.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let k = String(parts[0]).removingPercentEncoding ?? String(parts[0])
            let v = parts.count > 1 ? (String(parts[1]).removingPercentEncoding ?? String(parts[1])) : ""
            dict[k] = v
        }
        return dict
    }

    private func parseKeysFromDeleteXML(_ data: Data) -> [String] {
        guard let xml = String(data: data, encoding: .utf8) else { return [] }
        var keys: [String] = []
        var searchStart = xml.startIndex
        while let openRange = xml.range(of: "<Key>", range: searchStart..<xml.endIndex),
              let closeRange = xml.range(of: "</Key>", range: openRange.upperBound..<xml.endIndex) {
            let raw = String(xml[openRange.upperBound..<closeRange.lowerBound])
            let unescaped = raw
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&apos;", with: "'")
                .replacingOccurrences(of: "&amp;", with: "&")
            keys.append(unescaped)
            searchStart = closeRange.upperBound
        }
        return keys
    }
}
