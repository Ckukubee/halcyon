import Foundation
import Combine

/// Coordinates multiple independent browser sessions (tabs), persists workspace state across launches,
/// supports bookmark jumping, and syncs credential updates.
@MainActor
public final class WorkspaceManager: ObservableObject {
    @Published public private(set) var sessions: [BrowserSession] = []
    @Published public var activeSessionId: UUID? = nil {
        didSet {
            if oldValue != activeSessionId {
                persistWorkspaceState()
            }
        }
    }

    private let connectionStore: ConnectionStore
    private let configurationOverride: URLSessionConfiguration?
    private let workspaceFileURL: URL
    private var hasRestoredWorkspace = false

    public init(
        connectionStore: ConnectionStore,
        configurationOverride: URLSessionConfiguration? = nil
    ) {
        self.connectionStore = connectionStore
        self.configurationOverride = configurationOverride
        self.workspaceFileURL = connectionStore.storageDirectory.appendingPathComponent("workspace_state.json")
    }

    public var activeSession: BrowserSession? {
        guard let activeSessionId else { return nil }
        return sessions.first { $0.id == activeSessionId }
    }

    @discardableResult
    public func openConnectionInNewTab(
        _ profile: ConnectionProfile,
        overrideBucket: String? = nil,
        overridePrefix: String? = nil
    ) -> BrowserSession {
        let secret = connectionStore.secretKey(for: profile.id)
        let token = connectionStore.sessionToken(for: profile.id)
        let session = BrowserSession(
            connection: profile,
            secretKey: secret,
            sessionToken: token,
            configurationOverride: configurationOverride
        )
        if let overrideBucket, !overrideBucket.isEmpty {
            session.currentBucket = overrideBucket
            session.currentPrefix = ConnectionProfile.normalizedPrefix(overridePrefix ?? "")
        } else if !profile.defaultBucket.isEmpty {
            session.currentBucket = profile.defaultBucket
            session.currentPrefix = ConnectionProfile.normalizedPrefix(profile.defaultPrefix)
        } else if let lastCustomBucket = profile.customBuckets.last, !lastCustomBucket.isEmpty {
            session.currentBucket = lastCustomBucket
            session.currentPrefix = ConnectionProfile.normalizedPrefix(overridePrefix ?? profile.defaultPrefix)
        }
        attachCallbacks(to: session)
        sessions.append(session)
        activeSessionId = session.id
        persistWorkspaceState()
        Task {
            await session.connectInitial(overrideBucket: overrideBucket, overridePrefix: overridePrefix)
        }
        return session
    }

    @discardableResult
    public func openOrFocusConnection(_ profile: ConnectionProfile) -> BrowserSession {
        if let existing = sessions.first(where: { $0.connection.id == profile.id }) {
            activeSessionId = existing.id
            return existing
        }
        return openConnectionInNewTab(profile)
    }

    public func openBookmark(_ bookmark: BookmarkItem) {
        guard let profile = connectionStore.connection(for: bookmark.connectionId) else { return }
        if let active = activeSession, active.connection.id == profile.id {
            Task {
                await active.selectBucket(bookmark.bucket, initialPrefix: bookmark.prefix)
            }
        } else {
            openConnectionInNewTab(
                profile,
                overrideBucket: bookmark.bucket,
                overridePrefix: bookmark.prefix
            )
        }
    }

    public func selectTab(at index: Int) {
        guard index >= 0 && index < sessions.count else { return }
        activeSessionId = sessions[index].id
    }

    public func closeSession(_ sessionId: UUID) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionId }) else { return }
        sessions.remove(at: index)
        if activeSessionId == sessionId {
            if sessions.isEmpty {
                activeSessionId = nil
            } else {
                let nextIndex = min(index, sessions.count - 1)
                activeSessionId = sessions[nextIndex].id
            }
        }
        persistWorkspaceState()
    }

    public func closeOtherSessions(keeping sessionId: UUID) {
        guard let target = sessions.first(where: { $0.id == sessionId }) else { return }
        sessions = [target]
        activeSessionId = target.id
        persistWorkspaceState()
    }

    public func syncUpdatedConnection(_ profile: ConnectionProfile) {
        let secret = connectionStore.secretKey(for: profile.id)
        let token = connectionStore.sessionToken(for: profile.id)
        for session in sessions where session.connection.id == profile.id {
            session.updateCredentials(connection: profile, secretKey: secret, sessionToken: token)
        }
    }

    private func syncCustomBuckets(_ customBuckets: [String], forConnectionId connectionId: UUID) {
        for session in sessions where session.connection.id == connectionId {
            session.syncCustomBuckets(customBuckets)
        }
    }

    public func closeSessions(forConnectionId connectionId: UUID) {
        let idsToClose = sessions.filter { $0.connection.id == connectionId }.map(\.id)
        for id in idsToClose {
            closeSession(id)
        }
    }

    /// Refreshes any open session currently viewing the target bucket/prefix where an upload finished.
    public func notifyUploadCompleted(connectionId: UUID, bucket: String, parentPrefix: String) {
        for session in sessions where session.connection.id == connectionId && session.currentBucket == bucket {
            if session.currentPrefix == parentPrefix || parentPrefix.hasPrefix(session.currentPrefix) {
                Task {
                    await session.refresh()
                }
            }
        }
    }

    // MARK: - Workspace Session Persistence

    public func restoreSessionsIfNeeded() {
        guard !hasRestoredWorkspace else { return }
        hasRestoredWorkspace = true
        guard sessions.isEmpty,
              FileManager.default.fileExists(atPath: workspaceFileURL.path),
              let data = try? Data(contentsOf: workspaceFileURL),
              let saved = try? JSONDecoder().decode(SavedWorkspaceState.self, from: data)
        else { return }

        var restoredSessions: [BrowserSession] = []
        for tab in saved.tabs {
            guard let profile = connectionStore.connection(for: tab.connectionId) else { continue }
            let secret = connectionStore.secretKey(for: profile.id)
            let token = connectionStore.sessionToken(for: profile.id)
            let session = BrowserSession(
                connection: profile,
                secretKey: secret,
                sessionToken: token,
                configurationOverride: configurationOverride
            )
            session.currentBucket = tab.bucket
            session.currentPrefix = tab.prefix
            if let mode = tab.viewMode {
                session.viewMode = mode
            }
            attachCallbacks(to: session)
            restoredSessions.append(session)
            let bucketArg = tab.bucket.isEmpty ? nil : tab.bucket
            let prefixArg = tab.bucket.isEmpty ? nil : tab.prefix
            Task {
                await session.connectInitial(overrideBucket: bucketArg, overridePrefix: prefixArg)
            }
        }

        sessions = restoredSessions
        if let activeIdx = saved.activeIndex, activeIdx >= 0, activeIdx < restoredSessions.count {
            activeSessionId = restoredSessions[activeIdx].id
        } else {
            activeSessionId = restoredSessions.first?.id
        }
    }

    public func persistWorkspaceState() {
        let tabSnapshots = sessions.map { session in
            SavedSessionState(
                connectionId: session.connection.id,
                bucket: session.currentBucket,
                prefix: session.currentPrefix,
                viewMode: session.viewMode
            )
        }
        let activeIdx = activeSessionId.flatMap { id in sessions.firstIndex(where: { $0.id == id }) }
        let state = SavedWorkspaceState(tabs: tabSnapshots, activeIndex: activeIdx)
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: workspaceFileURL, options: .atomic)
        }
    }

    private func attachCallbacks(to session: BrowserSession) {
        session.onNavigationChanged = { [weak self] in
            self?.persistWorkspaceState()
        }
        session.onManualBucketEntered = { [weak self, weak session] bucketName in
            guard let self, let session else { return }
            if let updated = self.connectionStore.rememberCustomBucket(bucketName, for: session.connection.id) {
                self.syncCustomBuckets(updated.customBuckets, forConnectionId: updated.id)
            }
        }
        session.onManualBucketRemoved = { [weak self, weak session] bucketName in
            guard let self, let session else { return }
            if let updated = self.connectionStore.removeCustomBucket(bucketName, for: session.connection.id) {
                self.syncCustomBuckets(updated.customBuckets, forConnectionId: updated.id)
            }
        }
    }
}
