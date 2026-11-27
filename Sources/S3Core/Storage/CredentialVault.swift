import CryptoKit
import Foundation

/// Encrypts and stores sensitive S3 Secret Keys and optional STS Session Tokens locally using AES-GCM
/// with a 256-bit symmetric key saved at 0600 permissions inside the app support directory.
public final class CredentialVault {
    private let keyFileURL: URL
    private let secretsFileURL: URL
    private let tokensFileURL: URL
    private var cachedSecrets: [UUID: String] = [:]
    private var undecryptableRawEntries: [String: String] = [:]
    private var cachedTokens: [UUID: String] = [:]
    private var undecryptableTokenEntries: [String: String] = [:]
    public private(set) var hasLoadError: Bool = false
    private var hasTokenLoadError: Bool = false

    public var undecryptableEntryCount: Int {
        undecryptableRawEntries.count
    }

    public init(storageDirectory: URL) {
        self.keyFileURL = storageDirectory.appendingPathComponent(".vault.key")
        self.secretsFileURL = storageDirectory.appendingPathComponent("secrets.enc.json")
        self.tokensFileURL = storageDirectory.appendingPathComponent("tokens.enc.json")
        ensureDirectoryExists(storageDirectory)
        loadSecrets()
        loadTokens()
    }

    public func secretKey(for connectionId: UUID) -> String? {
        cachedSecrets[connectionId]
    }

    public func sessionToken(for connectionId: UUID) -> String? {
        cachedTokens[connectionId]
    }

    public func setSecretKey(_ secret: String, for connectionId: UUID) throws {
        if hasLoadError {
            throw S3Error.networkError("凭据库读取异常，为防止覆盖原有密钥已拒绝写入，请先检查 secrets.enc.json 与 .vault.key")
        }
        cachedSecrets[connectionId] = secret
        undecryptableRawEntries.removeValue(forKey: connectionId.uuidString)
        try persistSecrets()
    }

    public func setSessionToken(_ token: String?, for connectionId: UUID) throws {
        let trimmed = token?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            if cachedTokens[connectionId] == nil && undecryptableTokenEntries[connectionId.uuidString] == nil {
                return
            }
            if hasTokenLoadError {
                throw S3Error.networkError("临时令牌库读取异常，为防止覆盖已有凭据已拒绝写入")
            }
            cachedTokens.removeValue(forKey: connectionId)
            undecryptableTokenEntries.removeValue(forKey: connectionId.uuidString)
            try persistTokens()
            return
        }
        if hasTokenLoadError {
            throw S3Error.networkError("临时令牌库读取异常，为防止覆盖已有凭据已拒绝写入")
        }
        cachedTokens[connectionId] = trimmed
        undecryptableTokenEntries.removeValue(forKey: connectionId.uuidString)
        try persistTokens()
    }

    public func removeSecretKey(for connectionId: UUID) throws {
        if hasLoadError {
            throw S3Error.networkError("凭据库读取异常，为防止覆盖原有密钥已拒绝修改")
        }
        cachedSecrets.removeValue(forKey: connectionId)
        undecryptableRawEntries.removeValue(forKey: connectionId.uuidString)
        try persistSecrets()
    }

    public func removeSessionToken(for connectionId: UUID) throws {
        guard cachedTokens[connectionId] != nil || undecryptableTokenEntries[connectionId.uuidString] != nil else {
            return
        }
        if hasTokenLoadError {
            throw S3Error.networkError("临时令牌库读取异常，为防止覆盖已有凭据已拒绝修改")
        }
        cachedTokens.removeValue(forKey: connectionId)
        undecryptableTokenEntries.removeValue(forKey: connectionId.uuidString)
        try persistTokens()
    }

    // MARK: - Private

    private func ensureDirectoryExists(_ dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private func loadOrCreateSymmetricKey() throws -> SymmetricKey {
        let fm = FileManager.default
        if fm.fileExists(atPath: keyFileURL.path) {
            let data = try Data(contentsOf: keyFileURL)
            if data.count == 32 {
                return SymmetricKey(data: data)
            }
        }
        let newKey = SymmetricKey(size: .bits256)
        let keyData = newKey.withUnsafeBytes { Data($0) }
        try keyData.write(to: keyFileURL, options: .atomic)
        try fm.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: keyFileURL.path)
        return newKey
    }

    private func loadSecrets() {
        let fm = FileManager.default
        undecryptableRawEntries = [:]
        hasLoadError = false
        guard fm.fileExists(atPath: secretsFileURL.path) else { return }
        do {
            let key = try loadOrCreateSymmetricKey()
            let fileData = try Data(contentsOf: secretsFileURL)
            let rawMap = try JSONDecoder().decode([String: String].self, from: fileData)
            var decoded: [UUID: String] = [:]
            var unrecoverable: [String: String] = [:]
            for (idStr, base64Cipher) in rawMap {
                guard let uuid = UUID(uuidString: idStr),
                      let combined = Data(base64Encoded: base64Cipher)
                else {
                    unrecoverable[idStr] = base64Cipher
                    continue
                }
                do {
                    let sealedBox = try AES.GCM.SealedBox(combined: combined)
                    let plainData = try AES.GCM.open(sealedBox, using: key)
                    if let plainString = String(data: plainData, encoding: .utf8) {
                        decoded[uuid] = plainString
                    } else {
                        unrecoverable[idStr] = base64Cipher
                    }
                } catch {
                    unrecoverable[idStr] = base64Cipher
                }
            }
            cachedSecrets = decoded
            undecryptableRawEntries = unrecoverable
        } catch {
            hasLoadError = true
            cachedSecrets = [:]
        }
    }

    private func persistSecrets() throws {
        if hasLoadError {
            throw S3Error.networkError("凭据库读取异常，为防止覆盖原有密钥已拒绝写入")
        }
        let key = try loadOrCreateSymmetricKey()
        var encryptedMap: [String: String] = undecryptableRawEntries
        for (uuid, secret) in cachedSecrets {
            let sealed = try AES.GCM.seal(Data(secret.utf8), using: key)
            if let combined = sealed.combined {
                encryptedMap[uuid.uuidString] = combined.base64EncodedString()
            }
        }
        let jsonData = try JSONEncoder().encode(encryptedMap)
        try jsonData.write(to: secretsFileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: secretsFileURL.path)
    }

    private func loadTokens() {
        let fm = FileManager.default
        undecryptableTokenEntries = [:]
        hasTokenLoadError = false
        guard fm.fileExists(atPath: tokensFileURL.path) else { return }
        do {
            let key = try loadOrCreateSymmetricKey()
            let fileData = try Data(contentsOf: tokensFileURL)
            let rawMap = try JSONDecoder().decode([String: String].self, from: fileData)
            var decoded: [UUID: String] = [:]
            var unrecoverable: [String: String] = [:]
            for (idStr, base64Cipher) in rawMap {
                guard let uuid = UUID(uuidString: idStr),
                      let combined = Data(base64Encoded: base64Cipher)
                else {
                    unrecoverable[idStr] = base64Cipher
                    continue
                }
                do {
                    let sealedBox = try AES.GCM.SealedBox(combined: combined)
                    let plainData = try AES.GCM.open(sealedBox, using: key)
                    if let plainString = String(data: plainData, encoding: .utf8) {
                        decoded[uuid] = plainString
                    } else {
                        unrecoverable[idStr] = base64Cipher
                    }
                } catch {
                    unrecoverable[idStr] = base64Cipher
                }
            }
            cachedTokens = decoded
            undecryptableTokenEntries = unrecoverable
        } catch {
            hasTokenLoadError = true
            cachedTokens = [:]
        }
    }

    private func persistTokens() throws {
        if hasTokenLoadError {
            throw S3Error.networkError("临时令牌库读取异常，为防止覆盖已有凭据已拒绝写入")
        }
        let key = try loadOrCreateSymmetricKey()
        var encryptedMap: [String: String] = undecryptableTokenEntries
        for (uuid, token) in cachedTokens {
            let sealed = try AES.GCM.seal(Data(token.utf8), using: key)
            if let combined = sealed.combined {
                encryptedMap[uuid.uuidString] = combined.base64EncodedString()
            }
        }
        let jsonData = try JSONEncoder().encode(encryptedMap)
        try jsonData.write(to: tokensFileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: tokensFileURL.path)
    }
}
