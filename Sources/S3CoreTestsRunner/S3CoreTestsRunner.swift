import Foundation
import S3Core

@main
struct S3CoreTestsRunner {
    private static var passed = 0
    private static var failed = 0

    static func main() async {
        print("=== Running S3Client Core Automated Test Suite ===")

        await runTest("1. AWS SigV4 Encoding, Port Host Header & Presigned URL") {
            try testSigV4AndPresign()
        }

        await runTest("2. S3XMLParser Chunked Entities, Pagination & Errors") {
            try testXMLParser()
        }

        await runTest("3. CredentialVault & ConnectionStore Encrypted Persistence") {
            try await testCredentialVaultAndStore()
        }

        await runTest("4. Restricted Account (No ListBuckets) & Multi-Session Isolation") {
            try await testRestrictedAccountAndMultiSession()
        }

        await runTest("5. End-to-End Folder Create, Recursive Upload/Download, Range Preview & Batch Delete") {
            try await testEndToEndTransfersAndDelete()
        }

        await runTest("6. Office/PDF Quick Look Preview Caching, 30MB Threshold & Cache Cleanup") {
            try await testQuickLookPreviewCachingAndThreshold()
        }

        await runTest("7. Multipart Upload Assembly & Cancellation Abort Cleanup") {
            try await testMultipartUploadAndAbortCleanup()
        }

        await runTest("8. Server-Side Rename/Move, Inline Text Save & Folder Size Stats") {
            try await testRenameMoveInlineSaveAndFolderStats()
        }

        await runTest("9. Upload Conflicts, Cross-Connection Copy, Session Restore, Bookmarks & LRU Cache") {
            try await testConflictsCrossCopySessionRestoreBookmarksAndLRU()
        }

        await runTest("10. Multi-Level Inline Tree Expansion, Miller Columns Drill-Down & Nested Rename") {
            try await testTreeAndMillerColumnsHierarchy()
        }

        await runTest("11. Folder Click Inspector Listing, Column Sync, Search & XML Quirks") {
            try await testFolderClickInspectorColumnSyncSearchAndXMLQuirks()
        }

        await runTest("12. Download Safety, Path Traversal, Multi-Dir Download, Folder Retry & Attempt Isolation") {
            try await testDownloadSafetyPathGuardsAndTransferRetries()
        }

        await runTest("13. Bucket/Endpoint Isolation, Conflict Guards, XML Root Validation, Limits, Vault & Delete Feedback") {
            try await testSessionIsolationConflictsXMLMultipartVaultAndDeleteFeedback()
        }

        await runTest("14. Connection Folders Create, Rename, Expand Persistence, Move & Safe Delete") {
            try await testConnectionFoldersPersistenceAndSafeDelete()
        }

        await runTest("15. Public Cloud Compatibility (AWS Redirect, STS Token, COS ListBuckets, Single/Fallback Delete, URL Encoding & Presets)") {
            try await testPublicCloudCompatibility()
        }

        await runTest("16. Preserve Empty Parent Directory on Delete All Files & Move Out") {
            try await testPreserveEmptyParentDirectoryOnDeleteAndMove()
        }

        await runTest("17. Manual Bucket Persistence Across Restart, Tab Close & ListBuckets Merge") {
            try await testManualBucketPersistenceAcrossRestartAndReopen()
        }

        print("=== Summary: \(passed) passed, \(failed) failed ===")
        if failed > 0 {
            exit(1)
        }
    }

    private static func runTest(_ name: String, _ block: () async throws -> Void) async {
        do {
            try await block()
            passed += 1
            print("[PASS] \(name)")
        } catch {
            failed += 1
            print("[FAIL] \(name): \(error)")
        }
    }

    private static func assert(_ condition: Bool, _ message: String) throws {
        if !condition {
            throw NSError(domain: "TestAssert", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    // MARK: - Test 1: AWS SigV4 & Presigned URL

    private static func testSigV4AndPresign() throws {
        // Test URI encoding preserves '/' when encodeSlash=false, encodes spaces as %20, and handles UTF-8
        let encoded = AWSV4Signer.s3URIComponentEncode("日志/2026 report/a+b.txt", encodeSlash: false)
        try assert(encoded.contains("%20report/a%2Bb.txt"), "Unexpected URI encoding: \(encoded)")
        try assert(!encoded.contains("+"), "Space or '+' must be percent-encoded")

        // Path-style with custom port :9000 and trailing slash folder key
        let comp = try AWSV4Signer.buildRequestComponents(
            endpoint: "http://192.168.1.50:9000",
            bucket: "my-bucket",
            key: "logs/2026/",
            queryItems: [],
            forcePathStyle: true
        )
        try assert(comp.hostHeader == "192.168.1.50:9000", "Host header must include :9000, got \(comp.hostHeader)")
        try assert(comp.canonicalURI == "/my-bucket/logs/2026/", "Trailing slash lost: \(comp.canonicalURI)")
        try assert(comp.url.absoluteString == "http://192.168.1.50:9000/my-bucket/logs/2026/", "URL mismatch: \(comp.url)")

        // Deterministic SigV4 test with fixed date
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000) // 2023-11-14T22:13:20Z
        var req1 = URLRequest(url: comp.url)
        req1.httpMethod = "GET"
        AWSV4Signer.signRequest(
            &req1,
            components: comp,
            accessKey: "minioadmin",
            secretKey: "minioadmin",
            region: "us-east-1",
            payloadSHA256: AWSV4Signer.sha256Hex(Data()),
            date: fixedDate
        )
        var req2 = URLRequest(url: comp.url)
        req2.httpMethod = "GET"
        AWSV4Signer.signRequest(
            &req2,
            components: comp,
            accessKey: "minioadmin",
            secretKey: "minioadmin",
            region: "us-east-1",
            payloadSHA256: AWSV4Signer.sha256Hex(Data()),
            date: fixedDate
        )
        let auth1 = req1.value(forHTTPHeaderField: "Authorization") ?? ""
        let auth2 = req2.value(forHTTPHeaderField: "Authorization") ?? ""
        try assert(auth1.hasPrefix("AWS4-HMAC-SHA256 Credential=minioadmin/20231114/us-east-1/s3/aws4_request"), "Unexpected auth header: \(auth1)")
        try assert(auth1 == auth2, "SigV4 signing must be deterministic")

        // Presigned URL validation
        let presigned = try AWSV4Signer.presignURL(
            endpoint: "http://192.168.1.50:9000",
            bucket: "my-bucket",
            key: "folder/hello world.txt",
            accessKey: "minioadmin",
            secretKey: "minioadmin",
            region: "us-east-1",
            forcePathStyle: true,
            expiresIn: 3600,
            date: fixedDate
        )
        let urlStr = presigned.absoluteString
        try assert(urlStr.contains("X-Amz-Algorithm=AWS4-HMAC-SHA256"), "Missing X-Amz-Algorithm")
        try assert(urlStr.contains("X-Amz-Expires=3600"), "Missing X-Amz-Expires")
        try assert(urlStr.contains("X-Amz-SignedHeaders=host"), "Missing X-Amz-SignedHeaders")
        try assert(urlStr.contains("X-Amz-Signature="), "Missing X-Amz-Signature")
        try assert(urlStr.contains("hello%20world.txt"), "Key encoding wrong in presigned URL: \(urlStr)")
    }

    // MARK: - Test 2: S3XMLParser

    private static func testXMLParser() throws {
        // Test XML with &amp; entity inside Key (causes XMLParser to split foundCharacters calls!)
        let listXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <ListBucketResult>
          <IsTruncated>true</IsTruncated>
          <NextContinuationToken>tok-123</NextContinuationToken>
          <CommonPrefixes><Prefix>logs/app &amp; web/</Prefix></CommonPrefixes>
          <Contents>
            <Key>logs/</Key>
            <Size>0</Size>
          </Contents>
          <Contents>
            <Key>logs/report &amp; summary.json</Key>
            <LastModified>2026-11-26T06:00:00.123Z</LastModified>
            <ETag>"abc123"</ETag>
            <Size>2048</Size>
          </Contents>
        </ListBucketResult>
        """
        let page = try S3XMLParser.parseListObjectsV2(Data(listXML.utf8), currentPrefix: "logs/")
        try assert(page.isTruncated, "Expected isTruncated == true")
        try assert(page.nextContinuationToken == "tok-123", "Unexpected continuation token")
        try assert(page.folders.count == 1 && page.folders[0].name == "app & web", "Entity folder name mangled: \(page.folders.map(\.name))")
        try assert(page.files.count == 1 && page.files[0].name == "report & summary.json", "Entity file name mangled: \(page.files.map(\.name))")
        try assert(page.files[0].size == 2048 && page.files[0].etag == "abc123", "File metadata mismatch")

        let errorXML = "<Error><Code>AccessDenied</Code><Message>Access &amp; Denied</Message></Error>"
        let parsedErr = S3XMLParser.parseError(Data(errorXML.utf8))
        try assert(parsedErr?.code == "AccessDenied" && parsedErr?.message == "Access & Denied", "Error XML parse failed")

        let deleteResultXML = "<DeleteResult><Error><Key>a.txt</Key><Code>AccessDenied</Code><Message>Forbidden</Message></Error></DeleteResult>"
        let deleteErrors = try S3XMLParser.parseDeleteResult(Data(deleteResultXML.utf8))
        try assert(deleteErrors.count == 1 && deleteErrors[0].key == "a.txt", "DeleteResult error parse failed")
    }

    // MARK: - Test 3: CredentialVault & ConnectionStore

    private static func testCredentialVaultAndStore() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("s3client-test-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let connId = UUID()
        let profile = ConnectionProfile(
            id: connId,
            name: "Local MinIO",
            endpoint: "http://127.0.0.1:9000",
            region: "us-east-1",
            accessKey: "AKIA_TEST",
            defaultBucket: "app-bucket",
            defaultPrefix: "/sub/path",
            forcePathStyle: true,
            allowInsecureSSL: true
        )
        let secret = "super-secret-key-!@#$%"

        await MainActor.run {
            let store = ConnectionStore(storageDirectory: tempDir)
            try? store.saveConnection(profile, secretKey: secret)
        }

        // Verify connections.json has NO plaintext secret and normalizes prefix
        let connectionsData = try Data(contentsOf: tempDir.appendingPathComponent("connections.json"))
        let connectionsJSON = String(decoding: connectionsData, as: UTF8.self)
        try assert(!connectionsJSON.contains(secret), "Secret key leaked into connections.json!")
        let jsonDecoder = JSONDecoder()
        jsonDecoder.dateDecodingStrategy = .iso8601
        let decodedProfiles = try jsonDecoder.decode([ConnectionProfile].self, from: connectionsData)
        try assert(decodedProfiles.first?.defaultPrefix == "sub/path/", "Prefix was not normalized: \(decodedProfiles.first?.defaultPrefix ?? "nil")")

        // Reload in fresh ConnectionStore instance and verify decryption
        let (loadedCount, loadedSecret) = await MainActor.run {
            let reloaded = ConnectionStore(storageDirectory: tempDir)
            return (reloaded.connections.count, reloaded.secretKey(for: connId))
        }
        try assert(loadedCount == 1, "Expected 1 reloaded connection")
        try assert(loadedSecret == secret, "Decrypted secret key mismatch")
    }

    // MARK: - Test 4: Restricted Account & Multi-Session Isolation

    private static func makeMockSessionConfig() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockS3URLProtocol.self]
        return config
    }

    private static func testRestrictedAccountAndMultiSession() async throws {
        MockS3URLProtocol.sharedStore.reset()
        MockS3URLProtocol.sharedStore.setForbidListBuckets(accessKey: "RESTRICTED_AK")
        MockS3URLProtocol.sharedStore.ensureBucket(host: "minio1.local:9000", bucket: "restricted-bucket")
        MockS3URLProtocol.sharedStore.putObject(
            host: "minio1.local:9000",
            bucket: "restricted-bucket",
            key: "team-a/hello.txt",
            object: .init(data: Data("hello".utf8), contentType: "text/plain", lastModified: Date(), etag: "e1", userMetadata: [:])
        )
        MockS3URLProtocol.sharedStore.ensureBucket(host: "ceph2.local:7480", bucket: "prod-backups")
        MockS3URLProtocol.sharedStore.putObject(
            host: "ceph2.local:7480",
            bucket: "prod-backups",
            key: "db.sql",
            object: .init(data: Data("SELECT 1;".utf8), contentType: "application/sql", lastModified: Date(), etag: "e2", userMetadata: [:])
        )

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("s3client-test-ws-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let p1 = ConnectionProfile(
            name: "Restricted MinIO",
            endpoint: "http://minio1.local:9000",
            accessKey: "RESTRICTED_AK",
            defaultBucket: "restricted-bucket",
            defaultPrefix: "team-a/"
        )
        let p2 = ConnectionProfile(
            name: "Ceph Prod",
            endpoint: "http://ceph2.local:7480",
            accessKey: "ADMIN_AK"
        )

        let (session1, session2) = await MainActor.run {
            let store = ConnectionStore(storageDirectory: tempDir)
            try? store.saveConnection(p1, secretKey: "sec1")
            try? store.saveConnection(p2, secretKey: "sec2")
            let ws = WorkspaceManager(connectionStore: store, configurationOverride: makeMockSessionConfig())
            let s1 = ws.openConnectionInNewTab(p1)
            let s2 = ws.openConnectionInNewTab(p2)
            return (s1, s2)
        }

        // Wait for initial async connect loads to finish
        for _ in 0..<50 {
            let done = await MainActor.run { !session1.isLoading && !session2.isLoading && (!session1.files.isEmpty || !session2.files.isEmpty) }
            if done { break }
            try await Task.sleep(for: .milliseconds(50))
        }

        let state = await MainActor.run {
            (
                s1Err: session1.errorMessage,
                s1Bucket: session1.currentBucket,
                s1Prefix: session1.currentPrefix,
                s1Files: session1.files.map(\.name),
                s2Err: session2.errorMessage,
                s2Bucket: session2.currentBucket,
                s2Files: session2.files.map(\.name)
            )
        }

        try assert(state.s1Err == nil, "Restricted account should not fail: \(state.s1Err ?? "")")
        try assert(state.s1Bucket == "restricted-bucket" && state.s1Prefix == "team-a/", "Restricted account bucket/prefix wrong")
        try assert(state.s1Files == ["hello.txt"], "Restricted session files mismatch: \(state.s1Files)")
        try assert(state.s2Err == nil, "Session 2 failed: \(state.s2Err ?? "")")
        try assert(state.s2Bucket == "prod-backups" && state.s2Files == ["db.sql"], "Session 2 isolation failed: \(state.s2Files)")
    }

    // MARK: - Test 5: End-to-End Transfers, Range Preview & Recursive Delete

    private static func testEndToEndTransfersAndDelete() async throws {
        MockS3URLProtocol.sharedStore.reset()
        let host = "s3mock.local:9000"
        let bucket = "e2e-bucket"
        MockS3URLProtocol.sharedStore.ensureBucket(host: host, bucket: bucket)

        let profile = ConnectionProfile(
            name: "E2E Mock",
            endpoint: "http://\(host)",
            accessKey: "AK_E2E",
            defaultBucket: bucket
        )
        let config = makeMockSessionConfig()
        let service = S3Service(connection: profile, secretKey: "SK_E2E", configurationOverride: config)

        // 1. Create empty folder
        try await service.createFolder(bucket: bucket, folderKey: "manual-dir/")
        let rootPage = try await service.listObjectsV2(bucket: bucket, prefix: "")
        try assert(rootPage.folders.contains { $0.key == "manual-dir/" }, "Created folder not listed")

        // 2. Prepare local temp directory with nested files, empty subdir, and .DS_Store (should be ignored)
        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("s3e2e-\(UUID().uuidString)")
        let uploadFolder = tmpRoot.appendingPathComponent("upload-bundle", isDirectory: true)
        let nestedSubdir = uploadFolder.appendingPathComponent("nested", isDirectory: true)
        let emptySubdir = uploadFolder.appendingPathComponent("empty-sub", isDirectory: true)
        let downloadTarget = tmpRoot.appendingPathComponent("downloaded", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedSubdir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: emptySubdir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: downloadTarget, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let largeLogData = Data(repeating: 0x41, count: 700 * 1024) // 700 KB 'A's (> 512 KB preview limit)
        let jsonContent = Data("{\"status\":\"ok\",\"count\":42}".utf8)
        try largeLogData.write(to: uploadFolder.appendingPathComponent("app.log"))
        try jsonContent.write(to: nestedSubdir.appendingPathComponent("config.json"))
        try Data("ignored".utf8).write(to: uploadFolder.appendingPathComponent(".DS_Store"))

        // 3. Enqueue recursive upload via TransferManager
        let manager = await MainActor.run {
            TransferManager(maxConcurrent: 4, configurationOverride: config)
        }
        await manager.enqueueUpload(
            urls: [uploadFolder],
            connection: profile,
            secretKey: "SK_E2E",
            bucket: bucket,
            targetPrefix: "work/"
        )

        // Wait for uploads to complete
        for _ in 0..<100 {
            let active = await MainActor.run { manager.activeCount }
            if active == 0 { break }
            try await Task.sleep(for: .milliseconds(40))
        }

        let uploadFailed = await MainActor.run { manager.failedCount }
        try assert(uploadFailed == 0, "Expected 0 failed uploads, got \(uploadFailed)")
        try assert(MockS3URLProtocol.sharedStore.getObject(host: host, bucket: bucket, key: "work/upload-bundle/.DS_Store") == nil, ".DS_Store must be ignored")
        try assert(MockS3URLProtocol.sharedStore.getObject(host: host, bucket: bucket, key: "work/upload-bundle/empty-sub/") != nil, "Empty subfolder marker missing")

        // 4. Test HeadObject & Range-truncated preview (>512 KB)
        let logItem = S3ObjectItem(key: "work/upload-bundle/app.log", name: "app.log", isFolder: false, size: Int64(largeLogData.count))
        let meta = try await service.headObject(bucket: bucket, key: logItem.key)
        try assert(meta.contentLength == Int64(largeLogData.count), "HeadObject contentLength mismatch")

        let preview = try await service.fetchPreview(item: logItem, bucket: bucket)
        switch preview {
        case .text(let content, let isTruncated, let totalSize, let isLossyDecoded):
            try assert(isTruncated, "Expected 700 KB log preview to be truncated")
            try assert(!isLossyDecoded, "Expected ASCII log to decode cleanly without loss")
            try assert(content.utf8.count == Int(S3Service.maxPreviewTextBytes), "Expected 512 KB preview slice, got \(content.utf8.count)")
            try assert(totalSize == Int64(largeLogData.count), "Total size mismatch")
        default:
            try assert(false, "Expected text preview for .log file")
        }

        // 5. Recursive folder download via TransferManager
        let bundleFolderItem = S3ObjectItem(key: "work/upload-bundle/", name: "upload-bundle", isFolder: true)
        await manager.enqueueDownload(
            items: [bundleFolderItem],
            destinationURL: downloadTarget,
            isSingleFileSaveAs: false,
            connection: profile,
            secretKey: "SK_E2E",
            bucket: bucket,
            currentPrefix: "work/"
        )

        for _ in 0..<100 {
            let active = await MainActor.run { manager.activeCount }
            if active == 0 { break }
            try await Task.sleep(for: .milliseconds(40))
        }

        let downloadedLog = try Data(contentsOf: downloadTarget.appendingPathComponent("upload-bundle/app.log"))
        let downloadedJSON = try Data(contentsOf: downloadTarget.appendingPathComponent("upload-bundle/nested/config.json"))
        try assert(downloadedLog == largeLogData, "Downloaded log bytes mismatch")
        try assert(downloadedJSON == jsonContent, "Downloaded nested JSON bytes mismatch")
        try assert(FileManager.default.fileExists(atPath: downloadTarget.appendingPathComponent("upload-bundle/empty-sub").path), "Downloaded empty subdir missing")

        // 6. Recursive folder deletion (verifying Content-MD5 in MockS3URLProtocol)
        let session = await MainActor.run {
            BrowserSession(connection: profile, secretKey: "SK_E2E", configurationOverride: config)
        }
        await MainActor.run {
            session.currentBucket = bucket
            session.currentPrefix = "work/"
        }
        try await session.deleteSelectedItems([bundleFolderItem])

        let remainingSubtree = try await service.listAllObjectKeysRecursively(bucket: bucket, prefix: "work/upload-bundle/")
        try assert(remainingSubtree.isEmpty, "Expected all objects under work/upload-bundle/ to be deleted, remaining: \(remainingSubtree.map(\.key))")
        let remainingWorkParent = try await service.listAllObjectKeysRecursively(bucket: bucket, prefix: "work/")
        try assert(remainingWorkParent.map(\.key) == ["work/"], "Expected parent folder work/ marker to be preserved after deleting its only child folder, got: \(remainingWorkParent.map(\.key))")
    }

    // MARK: - Test 6: Office/PDF Quick Look Preview Caching & Threshold

    private static func testQuickLookPreviewCachingAndThreshold() async throws {
        let docx = S3ObjectItem(key: "docs/方案.docx", name: "方案.docx", isFolder: false, size: 1024)
        let xlsx = S3ObjectItem(key: "docs/财务报表_2026.xlsx", name: "财务报表_2026.xlsx", isFolder: false, size: 2048)
        let pptx = S3ObjectItem(key: "docs/汇报.pptx", name: "汇报.pptx", isFolder: false, size: 35 * 1024 * 1024)
        let pdf = S3ObjectItem(key: "docs/合同.pdf", name: "合同.pdf", isFolder: false, size: 4096)

        try assert(docx.isQuickLookPreviewable && !docx.isPDF, "DOCX should be Quick Look previewable")
        try assert(xlsx.isQuickLookPreviewable && !xlsx.isPDF, "XLSX should be Quick Look previewable")
        try assert(pptx.isQuickLookPreviewable && !pptx.isPDF, "PPTX should be Quick Look previewable")
        try assert(pdf.isQuickLookPreviewable && pdf.isPDF, "PDF should be both Quick Look and PDF")

        MockS3URLProtocol.sharedStore.reset()
        let host = "qlmock.local:9000"
        let bucket = "office-docs"
        let mockExcelBytes = Data("PK\u{03}\u{04}mock-xlsx-payload".utf8)
        MockS3URLProtocol.sharedStore.ensureBucket(host: host, bucket: bucket)
        MockS3URLProtocol.sharedStore.putObject(
            host: host,
            bucket: bucket,
            key: xlsx.key,
            object: .init(
                data: mockExcelBytes,
                contentType: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
                lastModified: Date(),
                etag: "xlsx-etag-1",
                userMetadata: [:]
            )
        )

        let profile = ConnectionProfile(name: "QL Mock", endpoint: "http://\(host)", accessKey: "AK_QL")
        let service = S3Service(connection: profile, secretKey: "SK_QL", configurationOverride: makeMockSessionConfig())

        let tempCacheDir = FileManager.default.temporaryDirectory.appendingPathComponent("s3client-ql-test-\(UUID().uuidString)")
        let cache = PreviewCacheManager(rootDirectory: tempCacheDir)
        defer { cache.clearAll() }

        let exactXlsx = S3ObjectItem(
            key: xlsx.key,
            name: xlsx.name,
            isFolder: false,
            size: Int64(mockExcelBytes.count),
            etag: "xlsx-etag-1"
        )

        // First fetch downloads from mock S3 and caches with exact filename
        let firstPreview = try await service.fetchPreview(item: exactXlsx, bucket: bucket, cacheManager: cache)
        switch firstPreview {
        case .quickLookFile(let cachedURL):
            try assert(cachedURL.lastPathComponent == "财务报表_2026.xlsx", "Cached filename must preserve extension: \(cachedURL.lastPathComponent)")
            let diskData = try Data(contentsOf: cachedURL)
            try assert(diskData == mockExcelBytes, "Cached Excel bytes mismatch")
        default:
            try assert(false, "Expected .quickLookFile for .xlsx")
        }

        let requestsAfterFirst = MockS3URLProtocol.sharedStore.recordedRequests.count
        // Second fetch must hit disk cache with zero extra network calls
        let secondPreview = try await service.fetchPreview(item: exactXlsx, bucket: bucket, cacheManager: cache)
        switch secondPreview {
        case .quickLookFile(let cachedURL):
            try assert(FileManager.default.fileExists(atPath: cachedURL.path), "Cache hit file missing")
        default:
            try assert(false, "Expected cached .quickLookFile on second fetch")
        }
        let requestsAfterSecond = MockS3URLProtocol.sharedStore.recordedRequests.count
        try assert(requestsAfterFirst == requestsAfterSecond, "Second preview fetch should hit cache without network request")

        // 35 MB file (> 30 MB threshold) returns .deferredQuickLook when not forced
        let largePreview = try await service.fetchPreview(item: pptx, bucket: bucket, cacheManager: cache, forceDownloadLargeFile: false)
        switch largePreview {
        case .deferredQuickLook(let totalSize):
            try assert(totalSize == pptx.size, "Deferred size mismatch")
        default:
            try assert(false, "Expected .deferredQuickLook for 35 MB file")
        }

        // Cleanup removes temporary cache directory
        cache.clearAll()
        try assert(!FileManager.default.fileExists(atPath: tempCacheDir.path), "PreviewCacheManager.clearAll() failed to remove directory")
    }

    // MARK: - Test 7: Multipart Upload & Cancellation Abort Cleanup

    private static func testMultipartUploadAndAbortCleanup() async throws {
        MockS3URLProtocol.sharedStore.reset()
        let host = "mp.local:9000"
        let bucket = "mp-bucket"
        MockS3URLProtocol.sharedStore.ensureBucket(host: host, bucket: bucket)

        let profile = ConnectionProfile(name: "MP Mock", endpoint: "http://\(host)", accessKey: "AK_MP")
        let service = S3Service(
            connection: profile,
            secretKey: "SK_MP",
            configurationOverride: makeMockSessionConfig(),
            multipartThresholdBytes: 128 * 1024,
            multipartChunkBytes: 64 * 1024
        )

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("s3mp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // 1. Complete 200 KB multipart upload (4 parts: 64+64+64+8 KB)
        let payload200KB = Data((0..<(200 * 1024)).map { UInt8($0 % 251) })
        let localFile = tmpDir.appendingPathComponent("bundle.bin")
        try payload200KB.write(to: localFile)

        try await service.uploadFile(
            localURL: localFile,
            bucket: bucket,
            key: "artifacts/bundle.bin",
            contentType: "application/octet-stream",
            onProgress: { _, _ in }
        )

        let stored = MockS3URLProtocol.sharedStore.getObject(host: host, bucket: bucket, key: "artifacts/bundle.bin")
        try assert(stored?.data == payload200KB, "Multipart assembled payload mismatch")
        try assert(MockS3URLProtocol.sharedStore.activeMultipartUploadCount == 0, "Multipart session should be finalized")

        // Verify multipart API calls were issued
        let urls = MockS3URLProtocol.sharedStore.recordedRequests.map(\.url)
        try assert(urls.contains { $0.contains("uploads=") }, "Expected InitiateMultipartUpload (?uploads=)")
        try assert(urls.contains { $0.contains("partNumber=4") }, "Expected 4th part upload")

        // 2. Cancel an in-flight multipart upload and verify AbortMultipartUpload cleans up
        let largePayload = Data((0..<(2 * 1024 * 1024)).map { UInt8($0 % 199) })
        let cancelFile = tmpDir.appendingPathComponent("cancel.bin")
        try largePayload.write(to: cancelFile)

        final class Box: @unchecked Sendable {
            var task: Task<Void, Error>?
        }
        let box = Box()
        let task = Task {
            try await service.uploadFile(
                localURL: cancelFile,
                bucket: bucket,
                key: "artifacts/cancelled.bin",
                contentType: "application/octet-stream"
            ) { sent, _ in
                if sent > 0 {
                    box.task?.cancel()
                }
            }
        }
        box.task = task

        do {
            try await task.value
            try assert(false, "Cancelled multipart upload should throw")
        } catch {
            // Expected cancellation or error
        }

        try assert(MockS3URLProtocol.sharedStore.activeMultipartUploadCount == 0, "AbortMultipartUpload did not clean up active uploadId")
        try assert(MockS3URLProtocol.sharedStore.getObject(host: host, bucket: bucket, key: "artifacts/cancelled.bin") == nil, "Cancelled upload must not produce object")
    }

    // MARK: - Test 8: Server-Side Rename/Move, Inline Text Save & Folder Size Stats

    private static func testRenameMoveInlineSaveAndFolderStats() async throws {
        MockS3URLProtocol.sharedStore.reset()
        let host = "ops.local:9000"
        let bucket = "ops-bucket"
        MockS3URLProtocol.sharedStore.ensureBucket(host: host, bucket: bucket)
        MockS3URLProtocol.sharedStore.putObject(
            host: host,
            bucket: bucket,
            key: "configs/app.json",
            object: .init(
                data: Data("{\"env\":\"dev\"}".utf8),
                contentType: "application/json",
                lastModified: Date(),
                etag: "e-cfg",
                userMetadata: ["owner": "devops"]
            )
        )
        MockS3URLProtocol.sharedStore.putObject(
            host: host,
            bucket: bucket,
            key: "configs/nested/db.yml",
            object: .init(
                data: Data("host: localhost\n".utf8),
                contentType: "text/yaml",
                lastModified: Date(),
                etag: "e-db",
                userMetadata: [:]
            )
        )

        let profile = ConnectionProfile(name: "Ops", endpoint: "http://\(host)", accessKey: "AK_OPS", defaultBucket: bucket)
        let config = makeMockSessionConfig()
        let session = await MainActor.run {
            BrowserSession(connection: profile, secretKey: "SK_OPS", configurationOverride: config)
        }
        await session.connectInitial()

        // 1. Folder stats
        let configsFolder = S3ObjectItem(key: "configs/", name: "configs", isFolder: true)
        await session.calculateFolderSize(for: configsFolder)
        let stats = await MainActor.run { session.folderStatsByKey["configs/"] }
        try assert(stats?.fileCount == 2 && stats?.totalBytes == Int64("{\"env\":\"dev\"}".utf8.count + "host: localhost\n".utf8.count), "Folder stats mismatch: \(String(describing: stats))")

        // 2. Enter configs/ and inline-edit app.json preserving user metadata
        await session.enterFolder(configsFolder)
        let appItem = try await MainActor.run {
            guard let item = session.files.first(where: { $0.name == "app.json" }) else {
                throw NSError(domain: "Test", code: 1, userInfo: [NSLocalizedDescriptionKey: "app.json missing"])
            }
            return item
        }
        await session.inspect(appItem)
        for _ in 0..<40 {
            let ready = await MainActor.run { session.inspectedMetadata != nil }
            if ready { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        try await session.saveEditedText("{\"env\":\"prod\"}", for: appItem)

        let updatedObj = MockS3URLProtocol.sharedStore.getObject(host: host, bucket: bucket, key: "configs/app.json")
        try assert(String(data: updatedObj?.data ?? Data(), encoding: .utf8) == "{\"env\":\"prod\"}", "Inline save content mismatch")
        try assert(updatedObj?.userMetadata["owner"] == "devops", "Inline save lost custom x-amz-meta-owner")

        // 3. Rename file app.json -> prod.json
        try await session.renameItem(appItem, to: "prod.json")
        try assert(MockS3URLProtocol.sharedStore.getObject(host: host, bucket: bucket, key: "configs/app.json") == nil, "Old key after rename still exists")
        try assert(MockS3URLProtocol.sharedStore.getObject(host: host, bucket: bucket, key: "configs/prod.json") != nil, "New renamed key missing")

        // 4. Move back up and rename folder configs/ -> settings/
        await session.goUp()
        try await session.renameItem(configsFolder, to: "settings")
        try assert(MockS3URLProtocol.sharedStore.getObject(host: host, bucket: bucket, key: "configs/prod.json") == nil, "Old folder child still exists")
        try assert(MockS3URLProtocol.sharedStore.getObject(host: host, bucket: bucket, key: "settings/prod.json") != nil, "Renamed folder child 1 missing")
        try assert(MockS3URLProtocol.sharedStore.getObject(host: host, bucket: bucket, key: "settings/nested/db.yml") != nil, "Renamed folder child 2 missing")

        // 5. Guard against moving folder into itself/subfolder
        let settingsFolder = S3ObjectItem(key: "settings/", name: "settings", isFolder: true)
        var threwSelfMove = false
        do {
            try await session.moveItems([settingsFolder], toDestinationPrefix: "settings/nested/")
        } catch {
            threwSelfMove = true
        }
        try assert(threwSelfMove, "Moving folder into its own subfolder must throw")

        // 6. Move file into archive/
        await session.navigateToPrefix("settings/")
        let prodItem = S3ObjectItem(key: "settings/prod.json", name: "prod.json", isFolder: false)
        try await session.moveItems([prodItem], toDestinationPrefix: "archive/")
        try assert(MockS3URLProtocol.sharedStore.getObject(host: host, bucket: bucket, key: "settings/prod.json") == nil, "Moved source file still exists")
        try assert(MockS3URLProtocol.sharedStore.getObject(host: host, bucket: bucket, key: "archive/prod.json") != nil, "Moved destination file missing")
    }

    // MARK: - Test 9: Conflicts, Cross-Connection Copy, Session Restore, Bookmarks & LRU

    private static func testConflictsCrossCopySessionRestoreBookmarksAndLRU() async throws {
        MockS3URLProtocol.sharedStore.reset()
        let hostA = "cluster-a.local:9000"
        let hostB = "cluster-b.local:9000"
        MockS3URLProtocol.sharedStore.ensureBucket(host: hostA, bucket: "src-bkt")
        MockS3URLProtocol.sharedStore.ensureBucket(host: hostB, bucket: "dst-bkt")

        MockS3URLProtocol.sharedStore.putObject(
            host: hostA,
            bucket: "src-bkt",
            key: "docs/readme.txt",
            object: .init(data: Data("from-cluster-a".utf8), contentType: "text/plain", lastModified: Date(), etag: "a1", userMetadata: [:])
        )
        MockS3URLProtocol.sharedStore.putObject(
            host: hostB,
            bucket: "dst-bkt",
            key: "target/readme.txt",
            object: .init(data: Data("existing-in-b".utf8), contentType: "text/plain", lastModified: Date(), etag: "b1", userMetadata: [:])
        )

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("s3v2-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let pA = ConnectionProfile(name: "Cluster A", endpoint: "http://\(hostA)", accessKey: "AK_A", defaultBucket: "src-bkt", defaultPrefix: "docs/")
        let pB = ConnectionProfile(name: "Cluster B", endpoint: "http://\(hostB)", accessKey: "AK_B", defaultBucket: "dst-bkt", defaultPrefix: "target/")
        let config = makeMockSessionConfig()

        // 1. Cross-connection copy with .keepBoth conflict resolution
        let transferMgr = await MainActor.run { TransferManager(maxConcurrent: 2, configurationOverride: config) }
        let itemToCopy = S3ObjectItem(key: "docs/readme.txt", name: "readme.txt", isFolder: false, size: 14)
        let payload = ObjectClipboard.Payload(
            sourceConnection: pA,
            sourceSecretKey: "SK_A",
            sourceBucket: "src-bkt",
            sourcePrefix: "docs/",
            items: [itemToCopy]
        )

        await transferMgr.enqueueCrossConnectionCopy(
            payload: payload,
            destConnection: pB,
            destSecretKey: "SK_B",
            destBucket: "dst-bkt",
            destPrefix: "target/",
            conflictResolution: .keepBoth,
            existingItemNames: ["readme.txt"]
        )
        for _ in 0..<80 {
            let active = await MainActor.run { transferMgr.activeCount }
            if active == 0 { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        try assert(MockS3URLProtocol.sharedStore.getObject(host: hostB, bucket: "dst-bkt", key: "target/readme.txt")?.data == Data("existing-in-b".utf8), "Original colliding file overwritten despite keepBoth")
        try assert(MockS3URLProtocol.sharedStore.getObject(host: hostB, bucket: "dst-bkt", key: "target/readme (1).txt")?.data == Data("from-cluster-a".utf8), "Cross-connection keepBoth copy missing")

        // 2. Upload conflict resolution (.skip and .keepBoth)
        let localReadme = tmpDir.appendingPathComponent("readme.txt")
        try Data("new-local-upload".utf8).write(to: localReadme)
        await transferMgr.enqueueUpload(
            urls: [localReadme],
            connection: pB,
            secretKey: "SK_B",
            bucket: "dst-bkt",
            targetPrefix: "target/",
            conflictResolution: .skip,
            existingItemNames: ["readme.txt", "readme (1).txt"]
        )
        for _ in 0..<40 {
            let active = await MainActor.run { transferMgr.activeCount }
            if active == 0 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        try assert(MockS3URLProtocol.sharedStore.getObject(host: hostB, bucket: "dst-bkt", key: "target/readme.txt")?.data == Data("existing-in-b".utf8), "Skip upload conflict overwrote file")

        await transferMgr.enqueueUpload(
            urls: [localReadme],
            connection: pB,
            secretKey: "SK_B",
            bucket: "dst-bkt",
            targetPrefix: "target/",
            conflictResolution: .keepBoth,
            existingItemNames: ["readme.txt", "readme (1).txt"]
        )
        for _ in 0..<40 {
            let active = await MainActor.run { transferMgr.activeCount }
            if active == 0 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        try assert(MockS3URLProtocol.sharedStore.getObject(host: hostB, bucket: "dst-bkt", key: "target/readme (2).txt")?.data == Data("new-local-upload".utf8), "Upload keepBoth should create readme (2).txt")

        // 3. Bookmarks & Workspace session persistence + restore
        let storeDir = tmpDir.appendingPathComponent("app-support")
        let restoredCheck = await MainActor.run { () -> (Int, String, String, Int) in
            let store = ConnectionStore(storageDirectory: storeDir)
            try? store.saveConnection(pA, secretKey: "SK_A")
            try? store.saveConnection(pB, secretKey: "SK_B")
            try? store.toggleBookmark(connectionId: pA.id, bucket: "src-bkt", prefix: "docs/", title: "Docs")

            let ws1 = WorkspaceManager(connectionStore: store, configurationOverride: config)
            ws1.openConnectionInNewTab(pA)
            ws1.openConnectionInNewTab(pB)
            ws1.selectTab(at: 0)

            let reloadedStore = ConnectionStore(storageDirectory: storeDir)
            let ws2 = WorkspaceManager(connectionStore: reloadedStore, configurationOverride: config)
            ws2.restoreSessionsIfNeeded()
            return (
                ws2.sessions.count,
                ws2.activeSession?.currentBucket ?? "",
                ws2.activeSession?.currentPrefix ?? "",
                reloadedStore.bookmarks.count
            )
        }
        try assert(restoredCheck.0 == 2, "Expected 2 restored tabs, got \(restoredCheck.0)")
        try assert(restoredCheck.1 == "src-bkt" && restoredCheck.2 == "docs/", "Restored active tab mismatch")
        try assert(restoredCheck.3 == 1, "Expected 1 persisted bookmark")

        // 4. PreviewCacheManager LRU eviction
        let lruDir = tmpDir.appendingPathComponent("lru-cache")
        let lruCache = PreviewCacheManager(rootDirectory: lruDir, maxCacheBytes: 1500)
        let item1 = S3ObjectItem(key: "f1.pdf", name: "f1.pdf", isFolder: false, size: 800, etag: "1")
        let item2 = S3ObjectItem(key: "f2.pdf", name: "f2.pdf", isFolder: false, size: 800, etag: "2")
        let u1 = lruCache.cachedFileURL(connectionId: pA.id, bucket: "b", item: item1)
        let u2 = lruCache.cachedFileURL(connectionId: pA.id, bucket: "b", item: item2)
        try FileManager.default.createDirectory(at: u1.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: u2.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: 800).write(to: u1)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -120)], ofItemAtPath: u1.path)
        try Data(repeating: 2, count: 800).write(to: u2)
        lruCache.enforceLimitIfNeeded()

        try assert(!FileManager.default.fileExists(atPath: u1.path), "LRU eviction should remove older f1.pdf")
        try assert(FileManager.default.fileExists(atPath: u2.path), "LRU eviction should keep newer f2.pdf")
    }

    // MARK: - Test 10: Multi-Level Inline Tree Expansion & Miller Columns Drill-Down

    private static func testTreeAndMillerColumnsHierarchy() async throws {
        MockS3URLProtocol.sharedStore.reset()
        let host = "hierarchy.local:9000"
        let bucket = "org-bucket"
        MockS3URLProtocol.sharedStore.ensureBucket(host: host, bucket: bucket)
        MockS3URLProtocol.sharedStore.putObject(
            host: host,
            bucket: bucket,
            key: "dept/eng/backend/api.yaml",
            object: .init(data: Data("port: 8080\n".utf8), contentType: "text/yaml", lastModified: Date(), etag: "h1", userMetadata: [:])
        )
        MockS3URLProtocol.sharedStore.putObject(
            host: host,
            bucket: bucket,
            key: "dept/eng/frontend/ui.tsx",
            object: .init(data: Data("export const App = () => null;\n".utf8), contentType: "text/plain", lastModified: Date(), etag: "h2", userMetadata: [:])
        )
        MockS3URLProtocol.sharedStore.putObject(
            host: host,
            bucket: bucket,
            key: "dept/hr/handbook.pdf",
            object: .init(data: Data("%PDF-1.4".utf8), contentType: "application/pdf", lastModified: Date(), etag: "h3", userMetadata: [:])
        )

        let profile = ConnectionProfile(name: "Hierarchy", endpoint: "http://\(host)", accessKey: "AK_H", defaultBucket: bucket)
        let session = await MainActor.run {
            BrowserSession(connection: profile, secretKey: "SK_H", configurationOverride: makeMockSessionConfig())
        }
        await session.connectInitial()

        // 1. Tree List View expansion: dept/ -> dept/eng/ -> dept/eng/backend/
        let dept = S3ObjectItem(key: "dept/", name: "dept", isFolder: true)
        let eng = S3ObjectItem(key: "dept/eng/", name: "eng", isFolder: true)
        let backend = S3ObjectItem(key: "dept/eng/backend/", name: "backend", isFolder: true)

        await session.toggleFolderExpansion(dept)
        await session.toggleFolderExpansion(eng)
        await session.toggleFolderExpansion(backend)

        let rows = await MainActor.run { session.flattenedTreeRows }
        // Expected flattened rows: dept(0), eng(1), backend(2), api.yaml(3), frontend(2), hr(1)
        let summary = rows.map { "\($0.item.name)@\($0.depth)" }
        try assert(summary == ["dept@0", "eng@1", "backend@2", "api.yaml@3", "frontend@2", "hr@1"], "Unexpected tree flattened rows: \(summary)")

        // 2. Rename nested file in-place (dept/eng/backend/api.yaml -> dept/eng/backend/server.yaml)
        let apiItem = await MainActor.run {
            session.item(forKey: "dept/eng/backend/api.yaml")!
        }
        try await session.renameItem(apiItem, to: "server.yaml")
        try assert(MockS3URLProtocol.sharedStore.getObject(host: host, bucket: bucket, key: "dept/eng/backend/api.yaml") == nil, "Old nested file key still exists")
        try assert(MockS3URLProtocol.sharedStore.getObject(host: host, bucket: bucket, key: "dept/eng/backend/server.yaml") != nil, "Renamed nested file missing in parent prefix")

        let rowsAfterRename = await MainActor.run { session.flattenedTreeRows.map { "\($0.item.name)@\($0.depth)" } }
        try assert(rowsAfterRename.contains("server.yaml@3"), "Expanded tree node did not refresh renamed nested file: \(rowsAfterRename)")

        // 3. Miller Columns View drill-down & branch switch
        await MainActor.run { session.viewMode = .columns }
        await session.selectColumnFolder(dept, atColumnIndex: 0)
        await session.selectColumnFolder(eng, atColumnIndex: 1)
        await session.selectColumnFolder(backend, atColumnIndex: 2)

        let cols4 = await MainActor.run { (cols: session.activeColumns, target: session.activeTargetPrefix) }
        try assert(cols4.cols.count == 4, "Expected 4 Miller columns, got \(cols4.cols.count)")
        try assert(cols4.cols[3].items.map(\.name) == ["server.yaml"], "Column 3 items mismatch: \(cols4.cols[3].items.map(\.name))")
        try assert(cols4.target == "dept/eng/backend/", "activeTargetPrefix mismatch: \(cols4.target)")

        // Switch branch in column 1 from eng/ -> hr/
        let hr = S3ObjectItem(key: "dept/hr/", name: "hr", isFolder: true)
        await session.selectColumnFolder(hr, atColumnIndex: 1)
        let colsSwitched = await MainActor.run { (cols: session.activeColumns, target: session.activeTargetPrefix) }
        try assert(colsSwitched.cols.count == 3, "Switching branch in col 1 should trim deeper columns, got \(colsSwitched.cols.count)")
        try assert(colsSwitched.cols[2].items.map(\.name) == ["handbook.pdf"], "Switched branch col 2 mismatch")
        try assert(colsSwitched.target == "dept/hr/", "Switched activeTargetPrefix mismatch")
    }

    // MARK: - Test 11: Folder Click Inspector Listing, Column Sync, Search & XML Quirks

    private static func testFolderClickInspectorColumnSyncSearchAndXMLQuirks() async throws {
        // 1. Parse pretty-printed XML with newlines, multiple Prefix inside CommonPrefixes, and EncodingType=url
        let quirkyXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <ns2:ListBucketResult xmlns:ns2="http://s3.amazonaws.com/doc/2006-03-01/">
            <EncodingType>url</EncodingType>
            <IsTruncated>false</IsTruncated>
            <ns2:Contents>
                <Key>
                    ora-backup/dump%201.dmp
                </Key>
                <Size>2048</Size>
            </ns2:Contents>
            <CommonPrefixes>
                <Prefix>
                    ora-backup/archive%2B2026/
                </Prefix>
                <Prefix>ora-backup/logs/</Prefix>
            </CommonPrefixes>
        </ns2:ListBucketResult>
        """
        let parsed = try S3XMLParser.parseListObjectsV2(Data(quirkyXML.utf8), currentPrefix: "ora-backup/")
        try assert(parsed.files.map(\.name) == ["dump 1.dmp"], "Expected decoded relative file name, got \(parsed.files.map(\.name))")
        try assert(parsed.folders.map(\.name) == ["archive+2026", "logs"], "Expected both CommonPrefixes parsed and decoded, got \(parsed.folders.map(\.name))")

        // 2. Folder inspect auto-loads subdirectory files & preserves children when top-level search matches folder
        MockS3URLProtocol.sharedStore.reset()
        let host = "ora.local:9000"
        let bucket = "bct-sysadmin-ora-data"
        MockS3URLProtocol.sharedStore.ensureBucket(host: host, bucket: bucket)
        MockS3URLProtocol.sharedStore.putObject(
            host: host,
            bucket: bucket,
            key: "ora-backup/dump1.dmp",
            object: .init(data: Data("dmp".utf8), contentType: "application/octet-stream", lastModified: Date(), etag: "o1", userMetadata: [:])
        )
        MockS3URLProtocol.sharedStore.putObject(
            host: host,
            bucket: bucket,
            key: "ora-backup/export.log",
            object: .init(data: Data("log".utf8), contentType: "text/plain", lastModified: Date(), etag: "o2", userMetadata: [:])
        )
        MockS3URLProtocol.sharedStore.putObject(
            host: host,
            bucket: bucket,
            key: "other/ignore.txt",
            object: .init(data: Data("x".utf8), contentType: "text/plain", lastModified: Date(), etag: "o3", userMetadata: [:])
        )

        let profile = ConnectionProfile(name: "OraMock", endpoint: "http://\(host)", accessKey: "AK_ORA", defaultBucket: bucket)
        let config = makeMockSessionConfig()
        let session = await MainActor.run {
            BrowserSession(connection: profile, secretKey: "SK_ORA", configurationOverride: config)
        }
        await session.connectInitial()

        let oraFolder = S3ObjectItem(key: "ora-backup/", name: "ora-backup", isFolder: true)
        await MainActor.run {
            session.searchQuery = "ora"
            session.selectedKeys = [oraFolder.key]
            session.inspect(oraFolder)
        }

        // Wait for inspect-triggered background loadSubdirectory to finish
        for _ in 0..<50 {
            let loaded = await MainActor.run { session.subdirectoryState(for: "ora-backup/") != nil }
            if loaded { break }
            try await Task.sleep(for: .milliseconds(20))
        }

        let inspectedChildren = await MainActor.run {
            session.subdirectoryItems(for: oraFolder.key, applySearch: false).map(\.name)
        }
        try assert(inspectedChildren == ["dump1.dmp", "export.log"], "Inspector folder listing mismatch: \(inspectedChildren)")

        // Expanding in treeList while searchQuery == "ora" should still show child files under ora-backup/
        await session.toggleFolderExpansion(oraFolder)
        let treeNames = await MainActor.run {
            session.flattenedTreeRows.map { "\($0.item.name)@\($0.depth)" }
        }
        try assert(treeNames == ["ora-backup@0", "dump1.dmp@1", "export.log@1"], "Tree rows under filtered folder mismatch: \(treeNames)")

        // 3. Switching from .treeList -> .columns with selected ora-backup/ syncs columnDrillPrefixes & Column 1 items
        await MainActor.run {
            session.viewMode = .columns
        }
        let syncedCols = await MainActor.run { session.activeColumns }
        try assert(syncedCols.count == 2, "Expected 2 columns after viewMode switch with selected folder, got \(syncedCols.count)")
        try assert(syncedCols[1].items.map(\.name) == ["dump1.dmp", "export.log"], "Synced column 1 items mismatch: \(syncedCols[1].items.map(\.name))")

        // 4. WorkspaceManager persists & restores session.viewMode == .columns
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("s3-viewmode-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let restoredMode = await MainActor.run { () -> BrowserViewMode? in
            let store = ConnectionStore(storageDirectory: tmpDir)
            try? store.saveConnection(profile, secretKey: "SK_ORA")
            let ws1 = WorkspaceManager(connectionStore: store, configurationOverride: config)
            let s1 = ws1.openConnectionInNewTab(profile)
            s1.viewMode = .columns

            let store2 = ConnectionStore(storageDirectory: tmpDir)
            let ws2 = WorkspaceManager(connectionStore: store2, configurationOverride: config)
            ws2.restoreSessionsIfNeeded()
            return ws2.activeSession?.viewMode
        }
        try assert(restoredMode == .columns, "Expected restored viewMode to be .columns, got \(String(describing: restoredMode))")
    }

    // MARK: - Test 12: Download Safety, Path Traversal, Multi-Dir Download, Folder Retry & Attempt Isolation

    private static func testDownloadSafetyPathGuardsAndTransferRetries() async throws {
        MockS3URLProtocol.sharedStore.reset()
        let host = "dl-safe.local:9000"
        let hostB = "dl-safe-b.local:9000"
        let bucket = "dl-bucket"
        MockS3URLProtocol.sharedStore.ensureBucket(host: host, bucket: bucket)
        MockS3URLProtocol.sharedStore.ensureBucket(host: hostB, bucket: bucket)

        MockS3URLProtocol.sharedStore.putObject(
            host: host,
            bucket: bucket,
            key: "good.txt",
            object: .init(data: Data("REPLACED_OK".utf8), contentType: "text/plain", lastModified: Date(), etag: "g1", userMetadata: [:])
        )
        MockS3URLProtocol.sharedStore.putObject(
            host: host,
            bucket: bucket,
            key: "dir1/report.csv",
            object: .init(data: Data("csv-one".utf8), contentType: "text/csv", lastModified: Date(), etag: "c1", userMetadata: [:])
        )
        MockS3URLProtocol.sharedStore.putObject(
            host: host,
            bucket: bucket,
            key: "dir2/report.csv",
            object: .init(data: Data("csv-two".utf8), contentType: "text/csv", lastModified: Date(), etag: "c2", userMetadata: [:])
        )
        MockS3URLProtocol.sharedStore.putObject(
            host: host,
            bucket: bucket,
            key: "evil/../sentinel.txt",
            object: .init(data: Data("PWNED".utf8), contentType: "text/plain", lastModified: Date(), etag: "e1", userMetadata: [:])
        )
        MockS3URLProtocol.sharedStore.putObject(
            host: host,
            bucket: bucket,
            key: "retry-dir/child.txt",
            object: .init(data: Data("RETRY_CHILD".utf8), contentType: "text/plain", lastModified: Date(), etag: "r1", userMetadata: [:])
        )
        MockS3URLProtocol.sharedStore.putObject(
            host: host,
            bucket: bucket,
            key: "cross-dir/item.txt",
            object: .init(data: Data("CROSS_ITEM".utf8), contentType: "text/plain", lastModified: Date(), etag: "x1", userMetadata: [:])
        )

        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("s3-t12-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let config = makeMockSessionConfig()
        let profile = ConnectionProfile(name: "DLSafe", endpoint: "http://\(host)", accessKey: "AK_DL", defaultBucket: bucket)
        let profileB = ConnectionProfile(name: "DLSafeB", endpoint: "http://\(hostB)", accessKey: "AK_DLB", defaultBucket: bucket)
        let service = S3Service(connection: profile, secretKey: "SK_DL", configurationOverride: config)

        // 1. S3-01 & S3-02: 404 download must NOT overwrite/delete existing local file or user .s3part file
        let reportURL = tmpRoot.appendingPathComponent("report.txt")
        let userPartURL = tmpRoot.appendingPathComponent("report.txt.s3part")
        try Data("ORIGINAL_CONTENT".utf8).write(to: reportURL)
        try Data("USER_PART_KEEP".utf8).write(to: userPartURL)

        var threw404 = false
        do {
            try await service.downloadFile(bucket: bucket, key: "missing-404.txt", destinationURL: reportURL) { _, _ in }
        } catch S3Error.httpError(let statusCode, _, _) where statusCode == 404 {
            threw404 = true
        }
        try assert(threw404, "Downloading missing key must throw HTTP 404")
        try assert(Data(contentsOf: reportURL) == Data("ORIGINAL_CONTENT".utf8), "404 download corrupted/deleted existing file")
        try assert(Data(contentsOf: userPartURL) == Data("USER_PART_KEEP".utf8), "404 download deleted user .s3part file")

        try await service.downloadFile(bucket: bucket, key: "good.txt", destinationURL: reportURL) { _, _ in }
        try assert(Data(contentsOf: reportURL) == Data("REPLACED_OK".utf8), "200 download failed to replace target")
        try assert(Data(contentsOf: userPartURL) == Data("USER_PART_KEEP".utf8), "200 download must not remove user .s3part file")

        // 2. S3-03: Traversal & symlink escape checks
        let sandboxDest = tmpRoot.appendingPathComponent("sandbox-dest")
        try FileManager.default.createDirectory(at: sandboxDest, withIntermediateDirectories: true)
        let outsideSentinel = tmpRoot.appendingPathComponent("sentinel.txt")
        try Data("SAFE".utf8).write(to: outsideSentinel)

        try assert(TransferManager.safeDestinationURL(under: sandboxDest, relativePath: "../sentinel.txt", isDirectory: false) == nil, "Must block .. traversal")
        try assert(TransferManager.safeDestinationURL(under: sandboxDest, relativePath: "evil\\..\\sentinel.txt", isDirectory: false) == nil, "Must block backslash")
        let symlinkSub = sandboxDest.appendingPathComponent("link-out")
        try FileManager.default.createSymbolicLink(at: symlinkSub, withDestinationURL: tmpRoot)
        try assert(TransferManager.safeDestinationURL(under: sandboxDest, relativePath: "link-out/sentinel.txt", isDirectory: false) == nil, "Must block symlink escape")

        let manager = await MainActor.run { TransferManager(maxConcurrent: 2, configurationOverride: config) }
        await manager.enqueueDownload(
            items: [S3ObjectItem(key: "evil/", name: "evil", isFolder: true)],
            destinationURL: sandboxDest,
            isSingleFileSaveAs: false,
            connection: profile,
            secretKey: "SK_DL",
            bucket: bucket,
            currentPrefix: ""
        )
        let blockedStatus = await MainActor.run { manager.tasks.first?.status }
        if case .failed = blockedStatus {} else {
            try assert(false, "Expected traversal object task to fail, got \(String(describing: blockedStatus))")
        }
        try assert(Data(contentsOf: outsideSentinel) == Data("SAFE".utf8), "Sentinel outside download root was modified")

        // 3. S3-04: Multi-dir selected files preserve relative hierarchy and do not clobber each other
        let multiDir = tmpRoot.appendingPathComponent("multi-dir")
        try FileManager.default.createDirectory(at: multiDir, withIntermediateDirectories: true)
        await manager.enqueueDownload(
            items: [
                S3ObjectItem(key: "dir1/report.csv", name: "report.csv", isFolder: false, size: 7),
                S3ObjectItem(key: "dir2/report.csv", name: "report.csv", isFolder: false, size: 7)
            ],
            destinationURL: multiDir,
            isSingleFileSaveAs: false,
            connection: profile,
            secretKey: "SK_DL",
            bucket: bucket,
            currentPrefix: ""
        )
        for _ in 0..<60 {
            if await MainActor.run(body: { manager.activeCount == 0 }) { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        try assert(Data(contentsOf: multiDir.appendingPathComponent("dir1/report.csv")) == Data("csv-one".utf8), "dir1/report.csv mismatch")
        try assert(Data(contentsOf: multiDir.appendingPathComponent("dir2/report.csv")) == Data("csv-two".utf8), "dir2/report.csv mismatch")

        // 4. S3-05: Directory expansion failure keeps retry intact without writing over selected directory
        let retryDir = tmpRoot.appendingPathComponent("retry-dest")
        try FileManager.default.createDirectory(at: retryDir, withIntermediateDirectories: true)
        let keepMeURL = retryDir.appendingPathComponent("keep.me")
        try Data("KEEP_DIR_FILE".utf8).write(to: keepMeURL)

        MockS3URLProtocol.sharedStore.setFailNextListPrefix("retry-dir/")
        await manager.enqueueDownload(
            items: [S3ObjectItem(key: "retry-dir/", name: "retry-dir", isFolder: true)],
            destinationURL: retryDir,
            isSingleFileSaveAs: false,
            connection: profile,
            secretKey: "SK_DL",
            bucket: bucket,
            currentPrefix: ""
        )
        let failedDirTaskId = try await MainActor.run { () -> UUID in
            guard let t = manager.tasks.first(where: { $0.key == "retry-dir/" && $0.isDirectoryExpansionTask }) else {
                throw NSError(domain: "T12", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing directory expansion failed task"])
            }
            return t.id
        }
        await MainActor.run { manager.retryTask(failedDirTaskId) }
        for _ in 0..<80 {
            let done = await MainActor.run {
                manager.tasks.contains { $0.key == "retry-dir/child.txt" && $0.status == .completed }
            }
            if done { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        try assert(Data(contentsOf: keepMeURL) == Data("KEEP_DIR_FILE".utf8), "Directory retry modified existing directory content")
        try assert(Data(contentsOf: retryDir.appendingPathComponent("retry-dir/child.txt")) == Data("RETRY_CHILD".utf8), "Retried folder download missing child.txt")

        // 5. S3-06: Cross-connection directory expansion failure uses benign placeholder & retries cleanly
        MockS3URLProtocol.sharedStore.setFailNextListPrefix("cross-dir/")
        let crossPayload = ObjectClipboard.Payload(
            sourceConnection: profile,
            sourceSecretKey: "SK_DL",
            sourceBucket: bucket,
            sourcePrefix: "",
            items: [S3ObjectItem(key: "cross-dir/", name: "cross-dir", isFolder: true)]
        )
        await manager.enqueueCrossConnectionCopy(
            payload: crossPayload,
            destConnection: profileB,
            destSecretKey: "SK_DLB",
            destBucket: bucket,
            destPrefix: "copied/",
            conflictResolution: .overwrite,
            existingItemNames: []
        )
        let crossFailed = try await MainActor.run { () -> TransferTask in
            guard let t = manager.tasks.first(where: { $0.direction == .crossCopy && $0.isDirectoryExpansionTask }) else {
                throw NSError(domain: "T12", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing cross-copy expansion task"])
            }
            return t
        }
        try assert(!TransferManager.isOwnedStagingDirectory(crossFailed.localURL.deletingLastPathComponent()), "Placeholder must not look like owned staging dir")
        try assert(crossFailed.localURL.path != "/", "Placeholder must not be root '/'")
        await MainActor.run { manager.retryTask(crossFailed.id) }
        for _ in 0..<80 {
            if MockS3URLProtocol.sharedStore.getObject(host: hostB, bucket: bucket, key: "copied/cross-dir/item.txt") != nil {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        try assert(MockS3URLProtocol.sharedStore.getObject(host: hostB, bucket: bucket, key: "copied/cross-dir/item.txt")?.data == Data("CROSS_ITEM".utf8), "Retried cross-connection folder copy failed")

        // 6. S3-07: Cancel then immediately retry keeps new attempt isolated from old cancellation callback
        let cancelRetryDest = tmpRoot.appendingPathComponent("attempt-isolated.txt")
        await manager.enqueueDownload(
            items: [S3ObjectItem(key: "good.txt", name: "good.txt", isFolder: false, size: 11)],
            destinationURL: cancelRetryDest,
            isSingleFileSaveAs: true,
            connection: profile,
            secretKey: "SK_DL",
            bucket: bucket,
            currentPrefix: ""
        )
        let dlId = await MainActor.run { manager.tasks.first!.id }
        await MainActor.run {
            manager.cancelTask(dlId)
            manager.retryTask(dlId)
        }
        for _ in 0..<60 {
            let status = await MainActor.run { manager.tasks.first(where: { $0.id == dlId })?.status }
            if status == .completed { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let finalStatus = await MainActor.run { manager.tasks.first(where: { $0.id == dlId })?.status }
        try assert(finalStatus == .completed, "Immediate cancel+retry should finish .completed, got \(String(describing: finalStatus))")
    }

    // MARK: - Test 13: Bucket/Endpoint Isolation, Conflict Guards, XML Root Validation, Limits, Vault & Delete Feedback

    private static func testSessionIsolationConflictsXMLMultipartVaultAndDeleteFeedback() async throws {
        MockS3URLProtocol.sharedStore.reset()
        let hostA = "iso-a.local:9000"
        let hostB = "iso-b.local:9000"
        MockS3URLProtocol.sharedStore.ensureBucket(host: hostA, bucket: "bucket-a")
        MockS3URLProtocol.sharedStore.ensureBucket(host: hostA, bucket: "bucket-b")
        MockS3URLProtocol.sharedStore.ensureBucket(host: hostB, bucket: "bucket-b")

        MockS3URLProtocol.sharedStore.putObject(
            host: hostA,
            bucket: "bucket-a",
            key: "shared.txt",
            object: .init(data: Data("FROM_A".utf8), contentType: "text/plain", lastModified: Date(), etag: "a", userMetadata: [:])
        )
        MockS3URLProtocol.sharedStore.putObject(
            host: hostA,
            bucket: "bucket-b",
            key: "shared.txt",
            object: .init(data: Data("FROM_B".utf8), contentType: "text/plain", lastModified: Date(), etag: "b", userMetadata: [:])
        )
        MockS3URLProtocol.sharedStore.putObject(
            host: hostA,
            bucket: "bucket-b",
            key: "only-b.txt",
            object: .init(data: Data("ONLY_B".utf8), contentType: "text/plain", lastModified: Date(), etag: "ob", userMetadata: [:])
        )
        MockS3URLProtocol.sharedStore.putObject(
            host: hostB,
            bucket: "bucket-b",
            key: "host-b.txt",
            object: .init(data: Data("HOST_B".utf8), contentType: "text/plain", lastModified: Date(), etag: "hb", userMetadata: [:])
        )

        let config = makeMockSessionConfig()
        let profileA = ConnectionProfile(name: "IsoA", endpoint: "http://\(hostA)", accessKey: "AK_A", defaultBucket: "bucket-a")
        let session = await MainActor.run {
            BrowserSession(connection: profileA, secretKey: "SK_A", configurationOverride: config)
        }
        await session.connectInitial()

        // 1. S3-09: Failed bucket switch clears stale rows, and delayed response from bucket-a cannot overwrite bucket-b
        MockS3URLProtocol.sharedStore.setDelayMillisForBucketList(bucket: "bucket-a", millis: 140)
        let slowTask = Task { await session.selectBucket("bucket-a") }
        try await Task.sleep(for: .milliseconds(20))
        await session.selectBucket("bucket-b")
        await slowTask.value
        let bucketBFiles = await MainActor.run { session.files.map(\.name).sorted() }
        try assert(bucketBFiles == ["only-b.txt", "shared.txt"], "Delayed bucket-a list overwrote bucket-b: \(bucketBFiles)")

        MockS3URLProtocol.sharedStore.setDelayMillisForBucketList(bucket: "bucket-a", millis: 0)
        await session.selectBucket("missing-bucket")
        let missingFilesEmpty = await MainActor.run { session.files.isEmpty && session.errorMessage != nil }
        try assert(missingFilesEmpty, "Failed bucket switch must clear old rows and report error")

        // 2. S3-10: Editing endpoint clears old state & reloads from new endpoint
        let profileB = ConnectionProfile(id: profileA.id, name: "IsoB", endpoint: "http://\(hostB)", accessKey: "AK_B", defaultBucket: "bucket-b")
        await MainActor.run {
            session.updateCredentials(connection: profileB, secretKey: "SK_B")
        }
        for _ in 0..<50 {
            let names = await MainActor.run { session.files.map(\.name) }
            if names == ["host-b.txt"] { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let reloadedNames = await MainActor.run { session.files.map(\.name) }
        try assert(reloadedNames == ["host-b.txt"], "Endpoint update did not clear and reload from hostB: \(reloadedNames)")

        // 3. S3-08 + S3-11 + S3-14: Rename & move conflict protection + CopyObject XML root validation
        await session.selectBucket("bucket-b")
        MockS3URLProtocol.sharedStore.ensureBucket(host: hostA, bucket: "bucket-a")
        let sessionA = await MainActor.run {
            BrowserSession(connection: profileA, secretKey: "SK_A", configurationOverride: config)
        }
        await sessionA.connectInitial()
        await sessionA.selectBucket("bucket-b")

        MockS3URLProtocol.sharedStore.putObject(host: hostA, bucket: "bucket-b", key: "m1/dup.txt", object: .init(data: Data("1".utf8), contentType: "text/plain", lastModified: Date(), etag: "m1", userMetadata: [:]))
        MockS3URLProtocol.sharedStore.putObject(host: hostA, bucket: "bucket-b", key: "m2/dup.txt", object: .init(data: Data("2".utf8), contentType: "text/plain", lastModified: Date(), etag: "m2", userMetadata: [:]))
        MockS3URLProtocol.sharedStore.putObject(host: hostA, bucket: "bucket-b", key: "dest/dup.txt", object: .init(data: Data("ORIG_DEST".utf8), contentType: "text/plain", lastModified: Date(), etag: "md", userMetadata: [:]))

        var moveBlocked = false
        do {
            try await sessionA.moveItems([
                S3ObjectItem(key: "m1/dup.txt", name: "dup.txt", isFolder: false),
                S3ObjectItem(key: "m2/dup.txt", name: "dup.txt", isFolder: false)
            ], toDestinationPrefix: "dest/")
        } catch {
            moveBlocked = true
        }
        try assert(moveBlocked, "Moving conflicting duplicate names must throw before copying/deleting")
        try assert(MockS3URLProtocol.sharedStore.getObject(host: hostA, bucket: "bucket-b", key: "m1/dup.txt") != nil, "Source m1 deleted despite conflict")
        try assert(MockS3URLProtocol.sharedStore.getObject(host: hostA, bucket: "bucket-b", key: "dest/dup.txt")?.data == Data("ORIG_DEST".utf8), "Destination overwritten despite conflict")

        var renameBlocked = false
        do {
            try await sessionA.renameItem(S3ObjectItem(key: "only-b.txt", name: "only-b.txt", isFolder: false), to: "shared.txt")
        } catch {
            renameBlocked = true
        }
        try assert(renameBlocked, "Renaming to existing destination key must throw")

        // S3-14: CopyObject HTTP 200 with <ns2:Error> or empty XML must fail and NOT delete source
        MockS3URLProtocol.sharedStore.setNextCopyResponseOverride(
            statusCode: 200,
            xml: "<ns2:Error xmlns:ns2=\"http://s3.amazonaws.com/doc/2006-03-01/\"><Code>SlowDown</Code><Message>Busy</Message></ns2:Error>"
        )
        var copyErrCaught = false
        do {
            try await sessionA.renameItem(S3ObjectItem(key: "only-b.txt", name: "only-b.txt", isFolder: false), to: "renamed-safe.txt")
        } catch {
            copyErrCaught = true
        }
        try assert(copyErrCaught, "Namespaced HTTP 200 <Error> on CopyObject must throw")
        try assert(MockS3URLProtocol.sharedStore.getObject(host: hostA, bucket: "bucket-b", key: "only-b.txt") != nil, "Source deleted after failed CopyObject")

        // 4. S3-15 & S3-16: Non-UTF8 preview marks isLossyDecoded = true; saveEditedText checks inspectedItem
        let gbkBytes = Data([0xD6, 0xD0, 0xCE, 0xC4]) // "中文" in GBK (invalid UTF-8)
        MockS3URLProtocol.sharedStore.putObject(
            host: hostA,
            bucket: "bucket-b",
            key: "gbk.txt",
            object: .init(data: gbkBytes, contentType: "text/plain", lastModified: Date(), etag: "gbk", userMetadata: [:])
        )
        let gbkPreview = try await sessionA.makeService().fetchPreview(
            item: S3ObjectItem(key: "gbk.txt", name: "gbk.txt", isFolder: false, size: Int64(gbkBytes.count)),
            bucket: "bucket-b"
        )
        if case .text(_, _, _, let isLossy) = gbkPreview {
            try assert(isLossy, "Invalid UTF-8 bytes must set isLossyDecoded = true")
        } else {
            try assert(false, "Expected .text preview for gbk.txt")
        }

        let itemA = S3ObjectItem(key: "only-b.txt", name: "only-b.txt", isFolder: false, size: 6)
        let itemB = S3ObjectItem(key: "shared.txt", name: "shared.txt", isFolder: false, size: 6)
        await MainActor.run { sessionA.inspect(itemB) }
        try await Task.sleep(for: .milliseconds(40))
        try await sessionA.saveEditedText("UPDATED_A", for: itemA)
        let activeInspectedKey = await MainActor.run { sessionA.inspectedItem?.key }
        try assert(activeInspectedKey == "shared.txt", "Saving itemA must not hijack inspector currently showing itemB")

        // 5. S3-18 & S3-19: Dynamic multipart chunk sizing + premature EOF abort
        let chunk80G = S3Service.effectiveMultipartChunkSize(
            fileSize: 80 * 1024 * 1024 * 1024,
            preferredChunkBytes: 8 * 1024 * 1024
        )
        let parts80G = (Int64(80 * 1024 * 1024 * 1024) + Int64(chunk80G) - 1) / Int64(chunk80G)
        try assert(parts80G <= 10_000, "80 GiB object exceeded 10,000 parts with chunkSize=\(chunk80G)")

        let mpService = S3Service(
            connection: profileA,
            secretKey: "SK_A",
            configurationOverride: config,
            multipartThresholdBytes: 10 * 1024,
            multipartChunkBytes: 1024
        )
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("s3-t13-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let truncFile = tmpDir.appendingPathComponent("shrink.bin")
        try Data(repeating: 0x41, count: 64 * 1024).write(to: truncFile)
        MockS3URLProtocol.sharedStore.setOnFirstPartUpload {
            // Truncate source file mid-upload before remaining parts are read
            try? Data(repeating: 0x41, count: 2048).write(to: truncFile)
        }
        var eofCaught = false
        do {
            try await mpService.uploadFile(localURL: truncFile, bucket: "bucket-b", key: "shrink.bin", contentType: "application/octet-stream") { _, _ in }
        } catch {
            eofCaught = true
        }
        try assert(eofCaught, "Truncated multipart source file must fail instead of completing")
        try assert(MockS3URLProtocol.sharedStore.activeMultipartUploadCount == 0, "Failed truncated multipart upload must abort cleanly")
        try assert(MockS3URLProtocol.sharedStore.getObject(host: hostA, bucket: "bucket-b", key: "shrink.bin") == nil, "Truncated object must not exist")

        // 6. S3-22: CredentialVault single corrupt entry preservation & load-error guard
        let vaultDir = tmpDir.appendingPathComponent("vault-test")
        let id1 = UUID()
        let id2 = UUID()
        let id3 = UUID()
        do {
            let v1 = CredentialVault(storageDirectory: vaultDir)
            try v1.setSecretKey("SECRET_1", for: id1)
            try v1.setSecretKey("SECRET_2", for: id2)
        }
        let secretsURL = vaultDir.appendingPathComponent("secrets.enc.json")
        var rawDict = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: secretsURL))
        rawDict[id2.uuidString] = "CORRUPTED_BASE64_!@#$"
        try JSONEncoder().encode(rawDict).write(to: secretsURL, options: .atomic)

        let v2 = CredentialVault(storageDirectory: vaultDir)
        try assert(v2.secretKey(for: id1) == "SECRET_1", "Valid key id1 must still decrypt when id2 is corrupted")
        try assert(v2.undecryptableEntryCount == 1, "Expected 1 undecryptable entry isolated")
        try v2.setSecretKey("SECRET_3", for: id3)

        let rawAfterSave = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: secretsURL))
        try assert(rawAfterSave[id2.uuidString] == "CORRUPTED_BASE64_!@#$", "Corrupted entry must stay preserved on disk instead of wiped")
        let v3 = CredentialVault(storageDirectory: vaultDir)
        try assert(v3.secretKey(for: id1) == "SECRET_1" && v3.secretKey(for: id3) == "SECRET_3", "Valid keys lost after saving id3")

        // 7. S3-24: Partial delete failure propagates error, sets errorMessage, and refreshes surviving items
        MockS3URLProtocol.sharedStore.setForbiddenDeleteKeys(["only-b.txt"])
        var delFailed = false
        do {
            try await sessionA.deleteSelectedItems([
                S3ObjectItem(key: "only-b.txt", name: "only-b.txt", isFolder: false),
                S3ObjectItem(key: "shared.txt", name: "shared.txt", isFolder: false)
            ])
        } catch {
            delFailed = true
        }
        try assert(delFailed, "Partial delete failure must throw")
        let errAfterDel = await MainActor.run { (sessionA.errorMessage, sessionA.files.map(\.name)) }
        try assert(errAfterDel.0?.contains("部分对象删除失败") == true, "Missing partialDeleteFailure message: \(String(describing: errAfterDel.0))")
        try assert(!errAfterDel.1.contains("shared.txt") && errAfterDel.1.contains("only-b.txt"), "List did not refresh actual remaining objects: \(errAfterDel.1)")
    }

    // MARK: - Test 14: Connection Folders Create, Rename, Expand Persistence, Move & Safe Delete

    private static func testConnectionFoldersPersistenceAndSafeDelete() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("s3-folders-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let connA = ConnectionProfile(name: "Prod MinIO", endpoint: "http://10.0.0.1:9000", accessKey: "AKA")
        let connB = ConnectionProfile(name: "Test Ceph", endpoint: "http://10.0.0.2:8080", accessKey: "AKB")

        let prodId = try await MainActor.run { () -> UUID in
            let store = ConnectionStore(storageDirectory: tmpDir)
            try store.saveConnection(connA, secretKey: "SKA")
            try store.saveConnection(connB, secretKey: "SKB")

            let prod = try store.createFolder(named: "生产备份")
            _ = try store.createFolder(named: "测试环境")

            // Duplicate folder name (case-insensitive) must be rejected
            var dupThrown = false
            do {
                _ = try store.createFolder(named: "生产备份")
            } catch {
                dupThrown = true
            }
            try assert(dupThrown, "Duplicate folder name must throw")

            try store.moveConnection(id: connA.id, toFolder: prod.id)
            store.setFolderExpanded(id: prod.id, expanded: false)
            return prod.id
        }

        // Reload store from disk and verify folder assignment, ungrouped list, and expand state persist
        try await MainActor.run {
            let reloaded = ConnectionStore(storageDirectory: tmpDir)
            try assert(reloaded.folders.count == 2, "Expected 2 persisted folders, got \(reloaded.folders.count)")
            let loadedProd = reloaded.folder(for: prodId)
            try assert(loadedProd?.isExpanded == false, "Expected collapsed folder state to persist")
            try assert(reloaded.connections(inFolder: prodId).map(\.id) == [connA.id], "Expected connA inside prod folder")
            try assert(reloaded.connections(inFolder: nil).map(\.id) == [connB.id], "Expected connB in ungrouped root")

            try reloaded.renameFolder(id: prodId, to: "核心集群")
            try assert(reloaded.folder(for: prodId)?.name == "核心集群", "Rename folder did not update name")

            // Deleting folder must NOT delete connA; instead move connA back to ungrouped root
            try reloaded.deleteFolder(id: prodId)
            try assert(reloaded.folders.count == 1, "Expected 1 remaining folder after deletion")
            try assert(reloaded.connection(for: connA.id) != nil && reloaded.connection(for: connA.id)?.folderId == nil, "Deleting folder must preserve connection at root")
            try assert(Set(reloaded.connections(inFolder: nil).map(\.id)) == Set([connA.id, connB.id]), "Both connections must appear in ungrouped root")
        }
    }

    // MARK: - Test 15: Public Cloud Compatibility (AWS Redirect, STS, COS, Fallback Delete, URL Encoding, Presets)

    private static func testPublicCloudCompatibility() async throws {
        // 1. Provider preset & region inference checks
        try assert(ConnectionProfile.inferProviderPreset(endpoint: "https://oss-cn-shanghai.aliyuncs.com") == .aliyunOSS, "Failed to infer Aliyun OSS preset")
        try assert(ConnectionProfile.inferProviderPreset(endpoint: "https://cos.ap-guangzhou.myqcloud.com") == .tencentCOS, "Failed to infer Tencent COS preset")
        try assert(ConnectionProfile.inferRegion(fromEndpoint: "https://oss-cn-shanghai.aliyuncs.com") == "oss-cn-shanghai", "Aliyun OSS region inference mismatch")
        try assert(ConnectionProfile.inferRegion(fromEndpoint: "https://cos.ap-guangzhou.myqcloud.com") == "ap-guangzhou", "Tencent COS region inference mismatch")
        try assert(ConnectionProfile.inferRegion(fromEndpoint: "https://abc123.r2.cloudflarestorage.com") == "auto", "Cloudflare R2 region inference mismatch")
        try assert(ConnectionProfile.inferRegion(fromEndpoint: "https://s3.ap-southeast-1.amazonaws.com") == "ap-southeast-1", "AWS region inference mismatch")
        try assert(ConnectionProfile.inferRegion(fromEndpoint: "https://service.cos.myqcloud.com") == nil, "Tencent COS global list host must not infer 'service' as region")
        try assert(
            ConnectionProfile.detectBucketPrefixedEndpointWarning(
                endpoint: "https://my-assets.oss-cn-hangzhou.aliyuncs.com",
                bucket: "my-assets",
                forcePathStyle: false
            ) != nil,
            "Bucket-prefixed Virtual-Hosted endpoint must trigger warning"
        )

        // 2. STS Session Token encrypted persistence & cleanup
        let tmpVaultDir = FileManager.default.temporaryDirectory.appendingPathComponent("s3-sts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpVaultDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpVaultDir) }

        let stsConn = ConnectionProfile(
            name: "AWS STS",
            endpoint: "https://s3.us-east-1.amazonaws.com",
            region: "us-east-1",
            accessKey: "ASIA_STS_KEY",
            forcePathStyle: false
        )
        try await MainActor.run {
            let store = ConnectionStore(storageDirectory: tmpVaultDir)
            try store.saveConnection(stsConn, secretKey: "STS_SECRET", sessionToken: "IQoJb3JpZ2luX2VjECs=")
            let reloaded = ConnectionStore(storageDirectory: tmpVaultDir)
            try assert(reloaded.secretKey(for: stsConn.id) == "STS_SECRET", "STS secret reload mismatch")
            try assert(reloaded.sessionToken(for: stsConn.id) == "IQoJb3JpZ2luX2VjECs=", "STS token reload mismatch")
            try reloaded.deleteConnection(id: stsConn.id)
            let afterDelete = ConnectionStore(storageDirectory: tmpVaultDir)
            try assert(afterDelete.sessionToken(for: stsConn.id).isEmpty, "STS token must be removed when connection is deleted")
        }

        // 3. Presigned URL & signed request must embed STS Session Token properly
        let presignedSTS = try AWSV4Signer.presignURL(
            endpoint: "https://s3.us-east-1.amazonaws.com",
            bucket: "my-bucket",
            key: "folder/hello+world file.txt",
            accessKey: "ASIA_STS_KEY",
            secretKey: "STS_SECRET",
            region: "us-east-1",
            forcePathStyle: false,
            expiresIn: 600,
            sessionToken: "TOK_ABC/123=="
        )
        let presignedQuery = presignedSTS.query ?? ""
        try assert(presignedSTS.host == "my-bucket.s3.us-east-1.amazonaws.com", "Virtual-Hosted host mismatch: \(presignedSTS)")
        try assert(presignedQuery.contains("X-Amz-Security-Token=TOK_ABC%2F123%3D%3D"), "Presigned URL must include percent-encoded X-Amz-Security-Token")

        // 4. AWS Virtual-Hosted cross-region 301 auto-redirect + x-amz-security-token header + URL encoding listing + single/fallback delete
        MockS3URLProtocol.sharedStore.reset()
        MockS3URLProtocol.sharedStore.registerVirtualHostBaseDomain("s3.us-east-1.amazonaws.com")
        MockS3URLProtocol.sharedStore.registerVirtualHostBaseDomain("s3.ap-northeast-1.amazonaws.com")
        MockS3URLProtocol.sharedStore.registerVirtualHostBaseDomain("cos.ap-guangzhou.myqcloud.com")

        let tokyoBucket = "tokyo-assets"
        let specialKey = "docs/hello + world#1.txt"
        MockS3URLProtocol.sharedStore.putObject(
            host: "s3.ap-northeast-1.amazonaws.com",
            bucket: tokyoBucket,
            key: specialKey,
            object: MockS3URLProtocol.StoredObject(
                data: Data("tokyo-payload".utf8),
                contentType: "text/plain",
                lastModified: Date(),
                etag: "e1",
                userMetadata: [:]
            )
        )
        MockS3URLProtocol.sharedStore.putObject(
            host: "s3.ap-northeast-1.amazonaws.com",
            bucket: tokyoBucket,
            key: "docs/second.txt",
            object: MockS3URLProtocol.StoredObject(
                data: Data("second".utf8),
                contentType: "text/plain",
                lastModified: Date(),
                etag: "e2",
                userMetadata: [:]
            )
        )
        MockS3URLProtocol.sharedStore.setBucketRegionRedirect(
            bucket: tokyoBucket,
            expectedRegion: "ap-northeast-1",
            redirectEndpoint: "tokyo-assets.s3.ap-northeast-1.amazonaws.com"
        )

        let config = makeMockSessionConfig()
        let awsService = S3Service(
            connection: stsConn,
            secretKey: "STS_SECRET",
            sessionToken: "TOKEN_HEADER_VAL",
            configurationOverride: config
        )

        // List objects starts on us-east-1, hits 301 PermanentRedirect, caches ap-northeast-1 override, retries cleanly!
        let listed = try await awsService.listObjectsV2(bucket: tokyoBucket, prefix: "docs/")
        try assert(listed.files.map(\.key).contains(specialKey), "encoding-type=url must decode special key '+' and '#' cleanly, got \(listed.files.map(\.key))")

        let stsReq = MockS3URLProtocol.sharedStore.recordedRequests.last
        try assert(stsReq?.headers["x-amz-security-token"] == "TOKEN_HEADER_VAL", "Signed request must send x-amz-security-token header")
        try assert(stsReq?.url.contains("tokyo-assets.s3.ap-northeast-1.amazonaws.com") == true, "Redirected request must target bucket region endpoint")

        // Single-object delete uses HTTP DELETE /<key> instead of POST ?delete
        try await awsService.deleteObjects(bucket: tokyoBucket, keys: [specialKey])
        let delMethod = MockS3URLProtocol.sharedStore.recordedRequests.last?.method
        try assert(delMethod == "DELETE", "Single-key deletion must use standard HTTP DELETE, got \(delMethod ?? "nil")")
        try assert(MockS3URLProtocol.sharedStore.getObject(host: "s3.ap-northeast-1.amazonaws.com", bucket: tokyoBucket, key: specialKey) == nil, "Single deleted key must be removed")

        // Batch delete 501 fallback (Google Cloud Storage XML compatibility)
        MockS3URLProtocol.sharedStore.putObject(
            host: "s3.ap-northeast-1.amazonaws.com",
            bucket: tokyoBucket,
            key: "docs/third.txt",
            object: MockS3URLProtocol.StoredObject(data: Data("third".utf8), contentType: "text/plain", lastModified: Date(), etag: "e3", userMetadata: [:])
        )
        MockS3URLProtocol.sharedStore.setRejectBatchDeleteNotImplemented(true)
        try await awsService.deleteObjects(bucket: tokyoBucket, keys: ["docs/second.txt", "docs/third.txt"])
        try assert(MockS3URLProtocol.sharedStore.getObject(host: "s3.ap-northeast-1.amazonaws.com", bucket: tokyoBucket, key: "docs/second.txt") == nil, "Fallback delete must remove second.txt")
        try assert(MockS3URLProtocol.sharedStore.getObject(host: "s3.ap-northeast-1.amazonaws.com", bucket: tokyoBucket, key: "docs/third.txt") == nil, "Fallback delete must remove third.txt")

        // 5. Tencent COS ListBuckets global service.cos.myqcloud.com rewrite
        MockS3URLProtocol.sharedStore.ensureBucket(host: "cos.ap-guangzhou.myqcloud.com", bucket: "media-12500001")
        let cosConn = ConnectionProfile(
            name: "Tencent COS",
            endpoint: "https://cos.ap-guangzhou.myqcloud.com",
            region: "ap-guangzhou",
            accessKey: "COS_AK",
            forcePathStyle: false
        )
        let cosService = S3Service(connection: cosConn, secretKey: "COS_SK", configurationOverride: config)
        let cosBuckets = try await cosService.listBuckets()
        try assert(cosBuckets.map(\.name) == ["media-12500001"], "Tencent COS ListBuckets failed via service.cos.myqcloud.com, got \(cosBuckets.map(\.name))")
        try assert(MockS3URLProtocol.sharedStore.recordedRequests.last?.url.hasPrefix("https://service.cos.myqcloud.com") == true, "Tencent COS ListBuckets must automatically route to service.cos.myqcloud.com")
    }

    // MARK: - Test 16: Preserve Empty Parent Directory on Delete All Files & Move Out

    private static func testPreserveEmptyParentDirectoryOnDeleteAndMove() async throws {
        MockS3URLProtocol.sharedStore.reset()
        let host = "mock-preserve.local"
        let bucket = "preserve-bucket"
        MockS3URLProtocol.sharedStore.ensureBucket(host: host, bucket: bucket)

        // Scenario A: Markerless folder `photos/` with two files
        MockS3URLProtocol.sharedStore.putObject(
            host: host,
            bucket: bucket,
            key: "photos/a.jpg",
            object: MockS3URLProtocol.StoredObject(data: Data("A".utf8), contentType: "image/jpeg", lastModified: Date(), etag: "ea", userMetadata: [:])
        )
        MockS3URLProtocol.sharedStore.putObject(
            host: host,
            bucket: bucket,
            key: "photos/b.jpg",
            object: MockS3URLProtocol.StoredObject(data: Data("B".utf8), contentType: "image/jpeg", lastModified: Date(), etag: "eb", userMetadata: [:])
        )
        // Scenario B: Nested markerless folder `team/q4/`
        MockS3URLProtocol.sharedStore.putObject(
            host: host,
            bucket: bucket,
            key: "team/q4/report.pdf",
            object: MockS3URLProtocol.StoredObject(data: Data("R".utf8), contentType: "application/pdf", lastModified: Date(), etag: "er", userMetadata: [:])
        )
        // Scenario C: Folder slated for explicit folder deletion `obsolete/`
        MockS3URLProtocol.sharedStore.putObject(
            host: host,
            bucket: bucket,
            key: "obsolete/",
            object: MockS3URLProtocol.StoredObject(data: Data(), contentType: "application/x-directory", lastModified: Date(), etag: "eo0", userMetadata: [:])
        )
        MockS3URLProtocol.sharedStore.putObject(
            host: host,
            bucket: bucket,
            key: "obsolete/old.txt",
            object: MockS3URLProtocol.StoredObject(data: Data("OLD".utf8), contentType: "text/plain", lastModified: Date(), etag: "eo1", userMetadata: [:])
        )
        // Scenario D: Mixed multi-selection of parent folder `mixed/` + child `mixed/inner.txt`
        MockS3URLProtocol.sharedStore.putObject(
            host: host,
            bucket: bucket,
            key: "mixed/inner.txt",
            object: MockS3URLProtocol.StoredObject(data: Data("M".utf8), contentType: "text/plain", lastModified: Date(), etag: "em1", userMetadata: [:])
        )
        // Scenario E: Markerless folder `src/` whose file is moved out to `dst/`
        MockS3URLProtocol.sharedStore.putObject(
            host: host,
            bucket: bucket,
            key: "src/only.txt",
            object: MockS3URLProtocol.StoredObject(data: Data("SRC".utf8), contentType: "text/plain", lastModified: Date(), etag: "es1", userMetadata: [:])
        )

        let profile = ConnectionProfile(
            name: "Preserve Mock",
            endpoint: "http://\(host)",
            region: "us-east-1",
            accessKey: "AK_P",
            defaultBucket: bucket,
            forcePathStyle: true
        )
        let config = makeMockSessionConfig()
        let service = S3Service(connection: profile, secretKey: "SK_P", configurationOverride: config)
        let session = await MainActor.run {
            BrowserSession(connection: profile, secretKey: "SK_P", configurationOverride: config)
        }
        await MainActor.run {
            session.currentBucket = bucket
        }

        // A1: Deleting one of two files must NOT create an extra `photos/` marker while `photos/b.jpg` remains
        await session.navigateToPrefix("photos/")
        try await session.deleteSelectedItems([
            S3ObjectItem(key: "photos/a.jpg", name: "a.jpg", isFolder: false, size: 1)
        ])
        try assert(MockS3URLProtocol.sharedStore.getObject(host: host, bucket: bucket, key: "photos/") == nil, "Must not create marker while sibling file remains")
        try assert(MockS3URLProtocol.sharedStore.getObject(host: host, bucket: bucket, key: "photos/b.jpg") != nil, "Remaining sibling b.jpg missing")

        // A2: Deleting the last file inside `photos/` preserves `photos/` as an empty directory
        try await session.deleteSelectedItems([
            S3ObjectItem(key: "photos/b.jpg", name: "b.jpg", isFolder: false, size: 1)
        ])
        let photosMarker = MockS3URLProtocol.sharedStore.getObject(host: host, bucket: bucket, key: "photos/")
        try assert(photosMarker != nil && photosMarker?.data.isEmpty == true, "Expected 0-byte marker for emptied photos/ directory")
        let rootAfterA = try await service.listObjectsV2(bucket: bucket, prefix: "")
        try assert(rootAfterA.folders.contains(where: { $0.key == "photos/" }), "Emptied photos/ directory disappeared from root listing")

        // B: Deleting the only file inside nested markerless `team/q4/` preserves `team/q4/` and keeps `team/` visible
        await session.navigateToPrefix("team/q4/")
        try await session.deleteSelectedItems([
            S3ObjectItem(key: "team/q4/report.pdf", name: "report.pdf", isFolder: false, size: 1)
        ])
        try assert(MockS3URLProtocol.sharedStore.getObject(host: host, bucket: bucket, key: "team/q4/") != nil, "Expected nested parent folder marker team/q4/")
        let rootAfterB = try await service.listObjectsV2(bucket: bucket, prefix: "")
        let teamSubAfterB = try await service.listObjectsV2(bucket: bucket, prefix: "team/")
        try assert(rootAfterB.folders.contains(where: { $0.key == "team/" }), "Top folder team/ disappeared after nested file deletion")
        try assert(teamSubAfterB.folders.contains(where: { $0.key == "team/q4/" }), "Nested folder team/q4/ disappeared after deleting its last file")

        // C: Explicitly deleting folder `obsolete/` from root removes the folder completely without recreating it
        await session.navigateToPrefix("")
        try await session.deleteSelectedItems([
            S3ObjectItem(key: "obsolete/", name: "obsolete", isFolder: true, size: 0)
        ])
        let obsoleteAfterC = try await service.listAllObjectKeysRecursively(bucket: bucket, prefix: "obsolete/")
        try assert(obsoleteAfterC.isEmpty, "Explicitly deleted folder obsolete/ must stay deleted, got \(obsoleteAfterC.map { $0.key })")

        // D: Mixed selection of both `mixed/` folder and `mixed/inner.txt` child removes `mixed/` completely
        try await session.deleteSelectedItems([
            S3ObjectItem(key: "mixed/", name: "mixed", isFolder: true, size: 0),
            S3ObjectItem(key: "mixed/inner.txt", name: "inner.txt", isFolder: false, size: 1)
        ])
        let mixedAfterD = try await service.listAllObjectKeysRecursively(bucket: bucket, prefix: "mixed/")
        try assert(mixedAfterD.isEmpty, "Deleted folder mixed/ must not be recreated when child was also selected, got \(mixedAfterD.map { $0.key })")

        // E: Moving the last file out of markerless `src/` into `dst/` preserves `src/` as an empty directory
        await session.navigateToPrefix("src/")
        try await session.moveItems([
            S3ObjectItem(key: "src/only.txt", name: "only.txt", isFolder: false, size: 3)
        ], toDestinationPrefix: "dst/")
        try assert(MockS3URLProtocol.sharedStore.getObject(host: host, bucket: bucket, key: "dst/only.txt") != nil, "Moved file dst/only.txt missing")
        try assert(MockS3URLProtocol.sharedStore.getObject(host: host, bucket: bucket, key: "src/only.txt") == nil, "Original src/only.txt still exists after move")
        try assert(MockS3URLProtocol.sharedStore.getObject(host: host, bucket: bucket, key: "src/") != nil, "Expected source parent src/ marker preserved after moving all files out")
    }

    // MARK: - Test 17: Manual Bucket Persistence Across Restart, Tab Close & ListBuckets Merge

    private static func testManualBucketPersistenceAcrossRestartAndReopen() async throws {
        MockS3URLProtocol.sharedStore.reset()
        let host = "mock-manual-buckets.local"
        let hostNormal = "mock-normal-merge.local"
        MockS3URLProtocol.sharedStore.ensureBucket(host: host, bucket: "manual-a")
        MockS3URLProtocol.sharedStore.ensureBucket(host: host, bucket: "manual-b")
        MockS3URLProtocol.sharedStore.ensureBucket(host: hostNormal, bucket: "server-bucket")

        MockS3URLProtocol.sharedStore.putObject(
            host: host,
            bucket: "manual-a",
            key: "alpha/file.txt",
            object: MockS3URLProtocol.StoredObject(data: Data("A".utf8), contentType: "text/plain", lastModified: Date(), etag: "ea", userMetadata: [:])
        )
        MockS3URLProtocol.sharedStore.putObject(
            host: host,
            bucket: "manual-b",
            key: "beta/file.txt",
            object: MockS3URLProtocol.StoredObject(data: Data("B".utf8), contentType: "text/plain", lastModified: Date(), etag: "eb", userMetadata: [:])
        )

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("s3client-manual-buckets-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // 1. Verify backward compatibility decoding legacy connections.json without `customBuckets`
        let legacyConnId = UUID()
        let legacyJSON = """
        [
          {
            "id": "\(legacyConnId.uuidString)",
            "name": "Legacy Restricted Account",
            "endpoint": "http://\(host)",
            "region": "us-east-1",
            "accessKey": "AK_RESTRICTED_NO_LIST",
            "defaultBucket": "",
            "defaultPrefix": "",
            "forcePathStyle": true,
            "allowInsecureSSL": false,
            "createdAt": "2026-11-26T00:00:00Z"
          }
        ]
        """
        try Data(legacyJSON.utf8).write(to: tmpDir.appendingPathComponent("connections.json"))

        MockS3URLProtocol.sharedStore.setForbidListBuckets(accessKey: "AK_RESTRICTED_NO_LIST")
        let config = makeMockSessionConfig()

        // 2. Open restricted account with no defaultBucket, manually enter two buckets (`manual-a`, `manual-b`)
        let restrictedId: UUID = try await MainActor.run {
            let store1 = ConnectionStore(storageDirectory: tmpDir)
            try assert(store1.connections.count == 1 && store1.connections[0].id == legacyConnId, "Legacy connections.json without customBuckets failed to decode")
            try assert(store1.connections[0].customBuckets.isEmpty, "Legacy profile customBuckets must default to []")
            let profile = store1.connections[0]
            try store1.saveConnection(profile, secretKey: "SK_RES")
            return profile.id
        }

        let ws1 = await MainActor.run {
            let store1 = ConnectionStore(storageDirectory: tmpDir)
            return WorkspaceManager(connectionStore: store1, configurationOverride: config)
        }
        let restrictedProfile = await MainActor.run {
            ConnectionStore(storageDirectory: tmpDir).connection(for: restrictedId)!
        }
        let session1 = await MainActor.run {
            ws1.openConnectionInNewTab(restrictedProfile)
        }
        try await Task.sleep(for: .milliseconds(80))
        await session1.selectBucket("manual-a", rememberAsCustom: true)
        await session1.selectBucket("manual-b", rememberAsCustom: true)

        try await MainActor.run {
            let reloadedStore = ConnectionStore(storageDirectory: tmpDir)
            let savedCustom = reloadedStore.connection(for: restrictedId)?.customBuckets ?? []
            try assert(savedCustom == ["manual-a", "manual-b"], "Expected customBuckets [manual-a, manual-b], got \(savedCustom)")
        }

        // 3. Simulate app restart (new ConnectionStore & WorkspaceManager) -> restores `manual-b` AND dropdown keeps `manual-a`, `manual-b`
        let (ws2, session2) = await MainActor.run { () -> (WorkspaceManager, BrowserSession) in
            let store2 = ConnectionStore(storageDirectory: tmpDir)
            let ws = WorkspaceManager(connectionStore: store2, configurationOverride: config)
            ws.restoreSessionsIfNeeded()
            return (ws, ws.activeSession!)
        }
        try await Task.sleep(for: .milliseconds(120))
        try await MainActor.run {
            try assert(session2.currentBucket == "manual-b", "Expected restored active bucket manual-b, got \(session2.currentBucket)")
            let names = session2.buckets.map(\.name)
            try assert(names.contains("manual-a") && names.contains("manual-b"), "Expected restored dropdown to preserve both manual-a and manual-b, got \(names)")
        }

        // 4. Close tab & reopen connection from sidebar -> still automatically opens last manual bucket `manual-b` with `manual-a` in list
        await MainActor.run {
            ws2.closeSession(session2.id)
        }
        let session3 = await MainActor.run {
            let latestProfile = ConnectionStore(storageDirectory: tmpDir).connection(for: restrictedId)!
            return ws2.openConnectionInNewTab(latestProfile)
        }
        try await Task.sleep(for: .milliseconds(120))
        try await MainActor.run {
            try assert(session3.currentBucket == "manual-b", "Reopened restricted connection must auto-open manual-b, got \(session3.currentBucket)")
            try assert(session3.errorMessage == nil, "Reopened connection must not fail with ListBuckets AccessDenied, got \(session3.errorMessage ?? "nil")")
            let names = session3.buckets.map(\.name)
            try assert(names.contains("manual-a") && names.contains("manual-b"), "Reopened dropdown must keep both manual buckets, got \(names)")
        }

        // 5. Normal account where server ListBuckets only returns `["server-bucket"]`, while `partner-bucket` was manually entered
        let normalProfile = ConnectionProfile(
            name: "Normal Account",
            endpoint: "http://\(hostNormal)",
            region: "us-east-1",
            accessKey: "AK_NORMAL",
            forcePathStyle: true
        )
        let (ws3, normalSession) = await MainActor.run { () -> (WorkspaceManager, BrowserSession) in
            let store3 = ConnectionStore(storageDirectory: tmpDir)
            try? store3.saveConnection(normalProfile, secretKey: "SK_NORM")
            let ws = WorkspaceManager(connectionStore: store3, configurationOverride: config)
            return (ws, ws.openConnectionInNewTab(normalProfile))
        }
        try await Task.sleep(for: .milliseconds(80))
        await normalSession.selectBucket("partner-bucket", rememberAsCustom: true)
        _ = ws3

        // Simulate app restart for normal account: background `listBuckets()` returning only ["server-bucket"] must merge rather than overwrite `partner-bucket`
        let (ws4, normalRestored) = await MainActor.run { () -> (WorkspaceManager, BrowserSession) in
            let store4 = ConnectionStore(storageDirectory: tmpDir)
            let ws = WorkspaceManager(connectionStore: store4, configurationOverride: config)
            ws.restoreSessionsIfNeeded()
            return (ws, ws.sessions.last!)
        }
        try await Task.sleep(for: .milliseconds(180))
        try await MainActor.run {
            _ = ws4
            try assert(normalRestored.currentBucket == "partner-bucket", "Normal account restart should restore partner-bucket, got \(normalRestored.currentBucket)")
            let mergedNames = normalRestored.buckets.map(\.name)
            try assert(mergedNames.contains("server-bucket") && mergedNames.contains("partner-bucket"), "Background listBuckets must merge server-bucket and partner-bucket, got \(mergedNames)")
        }

        // 6. Removing custom bucket persists across reload
        try await MainActor.run {
            session3.removeCustomBucket("manual-a")
            let store5 = ConnectionStore(storageDirectory: tmpDir)
            let updated = store5.connection(for: restrictedId)?.customBuckets ?? []
            try assert(updated == ["manual-b"], "Expected manual-a removed from connections.json, got \(updated)")
        }
    }
}
