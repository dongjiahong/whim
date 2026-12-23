import Foundation
import CWhimCore

struct WhimAttachment: Codable, Identifiable, Equatable {
    var id: String = ""
    var noteId: String = ""
    var sha256: String
    var mime: String
    var width: Int = 0
    var height: Int = 0
    var sizeBytes: Int64 = 0
    var sortOrder: Int = 0
    var deleted: Bool = false
    var updatedAt: Int64 = 0
    var localPath: String?

    enum CodingKeys: String, CodingKey {
        case id
        case noteId = "note_id"
        case sha256, mime, width, height
        case sizeBytes = "size_bytes"
        case sortOrder = "sort_order"
        case deleted
        case updatedAt = "updated_at"
        case localPath = "local_path"
    }
}

struct WhimNote: Codable, Identifiable, Equatable {
    let id: String
    let parentId: String?
    let content: String
    let tags: [String]?
    let attachments: [WhimAttachment]?
    let replyCount: Int?
    let pinned: Bool
    let archived: Bool
    let deleted: Bool
    let createdAt: Int64
    let updatedAt: Int64

    enum CodingKeys: String, CodingKey {
        case id, content, tags, attachments, pinned, archived, deleted
        case parentId = "parent_id"
        case replyCount = "reply_count"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

struct WhimNoteCursor: Codable, Equatable {
    let pinned: Bool
    let createdAt: Int64
    let id: String

    enum CodingKeys: String, CodingKey {
        case pinned, id
        case createdAt = "created_at"
    }
}

struct WhimNotePage: Codable {
    let notes: [WhimNote]
    let hasMore: Bool
    let nextCursor: WhimNoteCursor?

    enum CodingKeys: String, CodingKey {
        case notes
        case hasMore = "has_more"
        case nextCursor = "next_cursor"
    }
}

struct WhimStats: Codable, Equatable {
    let totalNotes: Int
    let totalTags: Int
    let activeDays: Int
    let dailyCounts: [String: Int]

    enum CodingKeys: String, CodingKey {
        case totalNotes = "total_notes"
        case totalTags = "total_tags"
        case activeDays = "active_days"
        case dailyCounts = "daily_counts"
    }
}

struct WhimTagNode: Codable, Identifiable, Equatable {
    var id: String { fullPath }
    let name: String
    let fullPath: String
    let count: Int
    let children: [WhimTagNode]?

    enum CodingKeys: String, CodingKey {
        case name
        case fullPath = "full_path"
        case count, children
    }
}

struct WhimPeerSyncStatus: Codable, Identifiable, Equatable {
    var id: String { addr.isEmpty ? peerId : addr }
    let peerId: String
    let displayName: String
    let addr: String
    let status: String // "synced" | "wrong_code" | "locked" | "error"
    let message: String

    enum CodingKeys: String, CodingKey {
        case peerId = "peer_id"
        case displayName = "display_name"
        case addr, status, message
    }
}

struct WhimSyncSummary: Codable {
    let peersFound: Int
    let peersSynced: Int
    let notesMerged: Int
    let blobsDownloaded: Int
    let blobsUploaded: Int
    let peers: [WhimPeerSyncStatus]?
    let errors: [String]?

    enum CodingKeys: String, CodingKey {
        case peersFound = "peers_found"
        case peersSynced = "peers_synced"
        case notesMerged = "notes_merged"
        case blobsDownloaded = "blobs_downloaded"
        case blobsUploaded = "blobs_uploaded"
        case peers, errors
    }
}

struct WhimLivePeerStatus: Codable, Identifiable, Equatable {
    var id: String { peerId.isEmpty ? addr : peerId }
    let peerId: String
    let displayName: String
    let addr: String
    let online: Bool
    let rttMs: Int64
    let lastPongAt: Int64
    let lastSyncAt: Int64
    let status: String
    let message: String?

    enum CodingKeys: String, CodingKey {
        case peerId = "peer_id"
        case displayName = "display_name"
        case addr, online
        case rttMs = "rtt_ms"
        case lastPongAt = "last_pong_at"
        case lastSyncAt = "last_sync_at"
        case status, message
    }
}

struct WhimCloudSyncConfig: Codable, Equatable {
    static let defaultProxyURL = "127.0.0.1:7890"

    var enabled: Bool
    var endpoint: String
    var bucket: String
    var region: String
    var prefix: String
    var accessKeyId: String
    var secretAccessKey: String
    var encryptionKey: String
    var autoFallback: Bool
    var intervalSec: Int
    var hasSecretAccessKey: Bool
    var hasEncryptionKey: Bool
    var proxyEnabled: Bool
    var proxyUrl: String

    static let empty = WhimCloudSyncConfig(
        enabled: false,
        endpoint: "",
        bucket: "",
        region: "auto",
        prefix: "whim",
        accessKeyId: "",
        secretAccessKey: "",
        encryptionKey: "",
        autoFallback: true,
        intervalSec: 300,
        hasSecretAccessKey: false,
        hasEncryptionKey: false,
        proxyEnabled: false,
        proxyUrl: WhimCloudSyncConfig.defaultProxyURL
    )

    enum CodingKeys: String, CodingKey {
        case enabled, endpoint, bucket, region, prefix
        case accessKeyId = "access_key_id"
        case secretAccessKey = "secret_access_key"
        case encryptionKey = "encryption_key"
        case autoFallback = "auto_fallback"
        case intervalSec = "interval_sec"
        case hasSecretAccessKey = "has_secret_access_key"
        case hasEncryptionKey = "has_encryption_key"
        case proxyEnabled = "proxy_enabled"
        case proxyUrl = "proxy_url"
    }

    init(
        enabled: Bool = false,
        endpoint: String = "",
        bucket: String = "",
        region: String = "auto",
        prefix: String = "whim",
        accessKeyId: String = "",
        secretAccessKey: String = "",
        encryptionKey: String = "",
        autoFallback: Bool = true,
        intervalSec: Int = 300,
        hasSecretAccessKey: Bool = false,
        hasEncryptionKey: Bool = false,
        proxyEnabled: Bool = false,
        proxyUrl: String = WhimCloudSyncConfig.defaultProxyURL
    ) {
        self.enabled = enabled
        self.endpoint = endpoint
        self.bucket = bucket
        self.region = region
        self.prefix = prefix
        self.accessKeyId = accessKeyId
        self.secretAccessKey = secretAccessKey
        self.encryptionKey = encryptionKey
        self.autoFallback = autoFallback
        self.intervalSec = intervalSec
        self.hasSecretAccessKey = hasSecretAccessKey
        self.hasEncryptionKey = hasEncryptionKey
        self.proxyEnabled = proxyEnabled
        self.proxyUrl = proxyUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Self.defaultProxyURL : proxyUrl
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        endpoint = try c.decodeIfPresent(String.self, forKey: .endpoint) ?? ""
        bucket = try c.decodeIfPresent(String.self, forKey: .bucket) ?? ""
        region = try c.decodeIfPresent(String.self, forKey: .region) ?? "auto"
        prefix = try c.decodeIfPresent(String.self, forKey: .prefix) ?? "whim"
        accessKeyId = try c.decodeIfPresent(String.self, forKey: .accessKeyId) ?? ""
        secretAccessKey = try c.decodeIfPresent(String.self, forKey: .secretAccessKey) ?? ""
        encryptionKey = try c.decodeIfPresent(String.self, forKey: .encryptionKey) ?? ""
        autoFallback = try c.decodeIfPresent(Bool.self, forKey: .autoFallback) ?? true
        intervalSec = try c.decodeIfPresent(Int.self, forKey: .intervalSec) ?? 300
        hasSecretAccessKey = try c.decodeIfPresent(Bool.self, forKey: .hasSecretAccessKey) ?? !secretAccessKey.isEmpty
        hasEncryptionKey = try c.decodeIfPresent(Bool.self, forKey: .hasEncryptionKey) ?? !encryptionKey.isEmpty
        proxyEnabled = try c.decodeIfPresent(Bool.self, forKey: .proxyEnabled) ?? false
        let decodedProxy = try c.decodeIfPresent(String.self, forKey: .proxyUrl) ?? ""
        proxyUrl = decodedProxy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Self.defaultProxyURL : decodedProxy
    }
}

struct WhimCloudSyncStatus: Codable, Equatable {
    let enabled: Bool
    let configured: Bool
    let encrypted: Bool
    let syncing: Bool
    let lastSyncAt: Int64
    let lastMode: String
    let lastError: String
    let notesMerged: Int
    let blobsDownloaded: Int
    let blobsUploaded: Int

    enum CodingKeys: String, CodingKey {
        case enabled, configured, encrypted, syncing
        case lastSyncAt = "last_sync_at"
        case lastMode = "last_mode"
        case lastError = "last_error"
        case notesMerged = "notes_merged"
        case blobsDownloaded = "blobs_downloaded"
        case blobsUploaded = "blobs_uploaded"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        configured = try c.decodeIfPresent(Bool.self, forKey: .configured) ?? false
        encrypted = try c.decodeIfPresent(Bool.self, forKey: .encrypted) ?? false
        syncing = try c.decodeIfPresent(Bool.self, forKey: .syncing) ?? false
        lastSyncAt = try c.decodeIfPresent(Int64.self, forKey: .lastSyncAt) ?? 0
        lastMode = try c.decodeIfPresent(String.self, forKey: .lastMode) ?? ""
        lastError = try c.decodeIfPresent(String.self, forKey: .lastError) ?? ""
        notesMerged = try c.decodeIfPresent(Int.self, forKey: .notesMerged) ?? 0
        blobsDownloaded = try c.decodeIfPresent(Int.self, forKey: .blobsDownloaded) ?? 0
        blobsUploaded = try c.decodeIfPresent(Int.self, forKey: .blobsUploaded) ?? 0
    }
}

struct WhimSyncHealthStatus: Codable, Equatable {
    let state: String // "connected" | "offline" | "unpaired" | "wrong_code"
    let connected: Bool
    let onlinePeers: Int
    let totalPeers: Int
    let rttMs: Int64
    let lastPongAt: Int64
    let lastSyncAt: Int64
    let peerName: String?
    let errorMessage: String?
    let peers: [WhimLivePeerStatus]?
    let cloud: WhimCloudSyncStatus?

    static let initial = WhimSyncHealthStatus(
        state: "offline",
        connected: false,
        onlinePeers: 0,
        totalPeers: 0,
        rttMs: 0,
        lastPongAt: 0,
        lastSyncAt: 0,
        peerName: nil,
        errorMessage: nil,
        peers: nil,
        cloud: nil
    )

    enum CodingKeys: String, CodingKey {
        case state, connected
        case onlinePeers = "online_peers"
        case totalPeers = "total_peers"
        case rttMs = "rtt_ms"
        case lastPongAt = "last_pong_at"
        case lastSyncAt = "last_sync_at"
        case peerName = "peer_name"
        case errorMessage = "error_message"
        case peers, cloud
    }
}

struct WhimSyncPeer: Codable, Identifiable, Equatable {
    var id: String { peerId }
    let peerId: String
    let displayName: String
    let lastAddr: String
    let pairCode: String?
    let lastHeardAt: Int64
    let lastSyncAt: Int64

    enum CodingKeys: String, CodingKey {
        case peerId = "peer_id"
        case displayName = "display_name"
        case lastAddr = "last_addr"
        case pairCode = "pair_code"
        case lastHeardAt = "last_heard_at"
        case lastSyncAt = "last_sync_at"
    }
}

struct WhimDiscoveredPeer: Codable, Identifiable, Equatable {
    var id: String { peerId }
    let peerId: String
    let displayName: String
    let addr: String
    let paired: Bool

    enum CodingKeys: String, CodingKey {
        case peerId = "peer_id"
        case displayName = "display_name"
        case addr, paired
    }
}

struct SavedBlob: Codable {
    let sha256: String
    let localPath: String
    let sizeBytes: Int64
    let mime: String

    enum CodingKeys: String, CodingKey {
        case sha256
        case localPath = "local_path"
        case sizeBytes = "size_bytes"
        case mime
    }
}

struct ExportResult: Codable {
    let outputDir: String
    let filesWritten: [String]?
    let notesExported: Int
    let blobsCopied: Int

    enum CodingKeys: String, CodingKey {
        case outputDir = "output_dir"
        case filesWritten = "files_written"
        case notesExported = "notes_exported"
        case blobsCopied = "blobs_copied"
    }
}

struct StorageCleanupResult: Codable {
    let removedFiles: Int
    let freedBytes: Int64

    enum CodingKeys: String, CodingKey {
        case removedFiles = "removed_files"
        case freedBytes = "freed_bytes"
    }
}

struct TagRenameResult: Codable {
    let oldTag: String
    let newTag: String
    let updatedNotes: Int

    enum CodingKeys: String, CodingKey {
        case oldTag = "old_tag"
        case newTag = "new_tag"
        case updatedNotes = "updated_notes"
    }
}

struct BackupResult: Codable {
    let backupPath: String
    let backupDir: String
    let backupCount: Int
    let sizeBytes: Int64
    let createdAt: Int64
    let skipped: Bool

    enum CodingKeys: String, CodingKey {
        case backupPath = "backup_path"
        case backupDir = "backup_dir"
        case backupCount = "backup_count"
        case sizeBytes = "size_bytes"
        case createdAt = "created_at"
        case skipped
    }
}

struct BackupInfo: Codable, Identifiable, Equatable {
    var id: String { path }
    let name: String
    let path: String
    let sizeBytes: Int64
    let modTime: Int64

    enum CodingKeys: String, CodingKey {
        case name, path
        case sizeBytes = "size_bytes"
        case modTime = "mod_time"
    }
}

private struct Envelope<T: Decodable>: Decodable {
    let ok: Bool
    let data: T?
    let error: String?
}

enum WhimCoreError: LocalizedError {
    case bridge(String)
    var errorDescription: String? {
        switch self {
        case .bridge(let msg): return msg
        }
    }
}

final class CoreBridge {
    static let shared = CoreBridge()

    private init() {}

    private func decodeCString<T: Decodable>(_ ptr: UnsafeMutablePointer<CChar>?, as type: T.Type) throws -> T {
        guard let ptr else { throw WhimCoreError.bridge("nil response from core") }
        defer { WhimFreeString(ptr) }
        let str = String(cString: ptr)
        let env = try JSONDecoder().decode(Envelope<T>.self, from: Data(str.utf8))
        if env.ok, let data = env.data {
            return data
        }
        throw WhimCoreError.bridge(env.error ?? "unknown core error")
    }

    func initialize() throws {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("Whim", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let host = Host.current().localizedName ?? "Mac"
        _ = try dir.path.withCString { cDir in
            try host.withCString { cHost in
                try decodeCString(WhimInit(UnsafeMutablePointer(mutating: cDir), UnsafeMutablePointer(mutating: cHost)), as: String.self)
            }
        }
    }

    @discardableResult
    func startPeerServer(port: Int32 = 8788) throws -> Int {
        try decodeCString(WhimStartPeerServer(port), as: Int.self)
    }

    func saveBlob(data: Data, mime: String) throws -> SavedBlob {
        try data.withUnsafeBytes { rawBuf in
            try mime.withCString { cMime in
                try decodeCString(
                    WhimSaveBlob(UnsafeMutableRawPointer(mutating: rawBuf.baseAddress), Int32(data.count), UnsafeMutablePointer(mutating: cMime)),
                    as: SavedBlob.self
                )
            }
        }
    }

    func createNote(content: String, attachments: [WhimAttachment] = []) throws -> WhimNote {
        let attData = try JSONEncoder().encode(attachments)
        let attStr = String(data: attData, encoding: .utf8) ?? "[]"
        return try content.withCString { cContent in
            try attStr.withCString { cAtt in
                try decodeCString(
                    WhimCreateNote(UnsafeMutablePointer(mutating: cContent), UnsafeMutablePointer(mutating: cAtt)),
                    as: WhimNote.self
                )
            }
        }
    }

    func updateNote(
        id: String,
        content: String? = nil,
        pinned: Bool? = nil,
        archived: Bool? = nil,
        deleted: Bool? = nil,
        attachments: [WhimAttachment]? = nil
    ) throws -> WhimNote {
        var patch: [String: Any] = ["id": id]
        if let content { patch["content"] = content }
        if let pinned { patch["pinned"] = pinned }
        if let archived { patch["archived"] = archived }
        if let deleted { patch["deleted"] = deleted }
        if let attachments, !attachments.isEmpty {
            let attData = try JSONEncoder().encode(attachments)
            if let arr = try JSONSerialization.jsonObject(with: attData) as? [[String: Any]] {
                patch["attachments"] = arr
            }
        }
        let jsonData = try JSONSerialization.data(withJSONObject: patch)
        let jsonStr = String(data: jsonData, encoding: .utf8) ?? "{}"
        return try jsonStr.withCString { cPatch in
            try decodeCString(WhimUpdateNote(UnsafeMutablePointer(mutating: cPatch)), as: WhimNote.self)
        }
    }

    func getNote(id: String) throws -> WhimNote {
        try id.withCString { cId in
            try decodeCString(WhimGetNote(UnsafeMutablePointer(mutating: cId)), as: WhimNote.self)
        }
    }

    func listNotes(
        query: String = "",
        tagPrefix: String = "",
        dateFromMs: Int64 = 0,
        dateToMs: Int64 = 0,
        includeArchived: Bool = false,
        onlyArchived: Bool = false,
        limit: Int = 50
    ) throws -> [WhimNote] {
        try listNotesPage(
            query: query,
            tagPrefix: tagPrefix,
            dateFromMs: dateFromMs,
            dateToMs: dateToMs,
            includeArchived: includeArchived,
            onlyArchived: onlyArchived,
            limit: limit
        ).notes
    }

    func listNotesPage(
        query: String = "",
        tagPrefix: String = "",
        dateFromMs: Int64 = 0,
        dateToMs: Int64 = 0,
        includeArchived: Bool = false,
        onlyArchived: Bool = false,
        onlyDeleted: Bool = false,
        onlyUntagged: Bool = false,
        onlyWithImages: Bool = false,
        parentId: String = "",
        limit: Int = 50,
        cursor: WhimNoteCursor? = nil
    ) throws -> WhimNotePage {
        var filter: [String: Any] = [
            "query": query,
            "tag_prefix": tagPrefix,
            "include_archived": includeArchived,
            "only_archived": onlyArchived,
            "only_deleted": onlyDeleted,
            "only_untagged": onlyUntagged,
            "only_with_images": onlyWithImages,
            "limit": limit
        ]
        if !parentId.isEmpty { filter["parent_id"] = parentId }
        if dateFromMs > 0 { filter["date_from_ms"] = dateFromMs }
        if dateToMs > 0 { filter["date_to_ms"] = dateToMs }
        if let cursor {
            filter["cursor"] = [
                "pinned": cursor.pinned,
                "created_at": cursor.createdAt,
                "id": cursor.id
            ]
        }
        let jsonData = try JSONSerialization.data(withJSONObject: filter)
        let jsonStr = String(data: jsonData, encoding: .utf8) ?? "{}"
        return try jsonStr.withCString { cFilter in
            try decodeCString(WhimListNotesPage(UnsafeMutablePointer(mutating: cFilter)), as: WhimNotePage.self)
        }
    }

    func getStats(days: Int32 = 90) throws -> WhimStats {
        try decodeCString(WhimGetStats(days), as: WhimStats.self)
    }

    func listRandomNotes(query: String = "", limit: Int32 = 10) throws -> [WhimNote] {
        try query.withCString { cQuery in
            try decodeCString(WhimListRandomNotes(UnsafeMutablePointer(mutating: cQuery), limit), as: [WhimNote].self)
        }
    }

    func listTodayNotes() throws -> [WhimNote] {
        try decodeCString(WhimListTodayNotes(), as: [WhimNote].self)
    }

    func listTagTree() throws -> [WhimTagNode] {
        try decodeCString(WhimListTagTree(), as: [WhimTagNode].self)
    }

    func syncOnce(timeoutSec: Int32 = 8) throws -> WhimSyncSummary {
        try decodeCString(WhimSyncOnce(timeoutSec), as: WhimSyncSummary.self)
    }

    func checkSyncHealth(activeProbe: Bool = false) throws -> WhimSyncHealthStatus {
        try decodeCString(WhimCheckSyncHealth(activeProbe ? 1 : 0), as: WhimSyncHealthStatus.self)
    }

    func waitForChange(timeoutSec: Int32 = 25) -> Bool {
        (try? decodeCString(WhimWaitForChange(timeoutSec), as: Bool.self)) ?? false
    }

    func getPairCode() throws -> String {
        try decodeCString(WhimGetPairCode(), as: String.self)
    }

    func setPairCode(_ code: String) throws -> String {
        try code.withCString { cCode in
            try decodeCString(WhimSetPairCode(UnsafeMutablePointer(mutating: cCode)), as: String.self)
        }
    }

    func regeneratePairCode() throws -> String {
        try decodeCString(WhimRegeneratePairCode(), as: String.self)
    }

    func setManualPeers(_ addrs: [String]) throws {
        let data = try JSONEncoder().encode(addrs)
        let str = String(data: data, encoding: .utf8) ?? "[]"
        _ = try str.withCString { cAddrs in
            try decodeCString(WhimSetManualPeers(UnsafeMutablePointer(mutating: cAddrs)), as: String.self)
        }
    }

    func discoverLAN() throws -> [WhimDiscoveredPeer] {
        try decodeCString(WhimDiscoverLAN(), as: [WhimDiscoveredPeer].self)
    }

    func pairAndSync(addr: String, remoteCode: String) throws -> WhimSyncSummary {
        try addr.withCString { cAddr in
            try remoteCode.withCString { cCode in
                try decodeCString(
                    WhimPairAndSync(UnsafeMutablePointer(mutating: cAddr), UnsafeMutablePointer(mutating: cCode)),
                    as: WhimSyncSummary.self
                )
            }
        }
    }

    func listPairedPeers() throws -> [WhimSyncPeer] {
        try decodeCString(WhimListPairedPeers(), as: [WhimSyncPeer].self)
    }

    func removePairedPeer(peerId: String) throws {
        _ = try peerId.withCString { cId in
            try decodeCString(WhimRemovePairedPeer(UnsafeMutablePointer(mutating: cId)), as: String.self)
        }
    }

    func exportMarkdown(outDir: String) throws -> ExportResult {
        try "{}".withCString { cFilter in
            try outDir.withCString { cOut in
                try decodeCString(
                    WhimExportMarkdown(UnsafeMutablePointer(mutating: cFilter), UnsafeMutablePointer(mutating: cOut)),
                    as: ExportResult.self
                )
            }
        }
    }

    func cleanupOrphanBlobs(minAgeSec: Int32 = 0, dryRun: Bool = false) throws -> StorageCleanupResult {
        try decodeCString(WhimCleanupOrphanBlobs(minAgeSec, dryRun ? 1 : 0), as: StorageCleanupResult.self)
    }

    func createReply(parentId: String, content: String, attachments: [WhimAttachment] = []) throws -> WhimNote {
        let attData = try JSONEncoder().encode(attachments)
        let attStr = String(data: attData, encoding: .utf8) ?? "[]"
        return try parentId.withCString { cParent in
            try content.withCString { cContent in
                try attStr.withCString { cAtt in
                    try decodeCString(
                        WhimCreateReply(
                            UnsafeMutablePointer(mutating: cParent),
                            UnsafeMutablePointer(mutating: cContent),
                            UnsafeMutablePointer(mutating: cAtt)
                        ),
                        as: WhimNote.self
                    )
                }
            }
        }
    }

    func listReplies(parentId: String) throws -> [WhimNote] {
        try parentId.withCString { cParent in
            try decodeCString(WhimListReplies(UnsafeMutablePointer(mutating: cParent)), as: [WhimNote].self)
        }
    }

    func purgeNote(id: String) throws {
        _ = try id.withCString { cId in
            try decodeCString(WhimPurgeNote(UnsafeMutablePointer(mutating: cId)), as: String.self)
        }
    }

    @discardableResult
    func purgeOldDeleted(olderThanDays: Int32 = 0) throws -> Int {
        try decodeCString(WhimPurgeOldDeleted(olderThanDays), as: Int.self)
    }

    func renameTag(oldPrefix: String, newPrefix: String) throws -> TagRenameResult {
        try oldPrefix.withCString { cOld in
            try newPrefix.withCString { cNew in
                try decodeCString(
                    WhimRenameTag(UnsafeMutablePointer(mutating: cOld), UnsafeMutablePointer(mutating: cNew)),
                    as: TagRenameResult.self
                )
            }
        }
    }

    func backupDatabase(keepDays: Int32 = 7, force: Bool = false) throws -> BackupResult {
        try decodeCString(WhimBackupDatabase(keepDays, force ? 1 : 0), as: BackupResult.self)
    }

    func listBackups() throws -> [BackupInfo] {
        try decodeCString(WhimListBackups(), as: [BackupInfo].self)
    }

    func getLocalAddr() throws -> String {
        try decodeCString(WhimGetLocalAddr(), as: String.self)
    }

    func getCloudSyncConfig() throws -> WhimCloudSyncConfig {
        try decodeCString(WhimGetCloudSyncConfig(), as: WhimCloudSyncConfig.self)
    }

    func saveCloudSyncConfig(_ config: WhimCloudSyncConfig) throws -> WhimCloudSyncConfig {
        let data = try JSONEncoder().encode(config)
        let str = String(data: data, encoding: .utf8) ?? "{}"
        return try str.withCString { cStr in
            try decodeCString(WhimSaveCloudSyncConfig(UnsafeMutablePointer(mutating: cStr)), as: WhimCloudSyncConfig.self)
        }
    }

    func testCloudSync(_ config: WhimCloudSyncConfig) throws -> String {
        let data = try JSONEncoder().encode(config)
        let str = String(data: data, encoding: .utf8) ?? "{}"
        return try str.withCString { cStr in
            try decodeCString(WhimTestCloudSync(UnsafeMutablePointer(mutating: cStr)), as: String.self)
        }
    }

    func syncCloudNow(timeoutSec: Int32 = 30) throws -> WhimCloudSyncStatus {
        try decodeCString(WhimSyncCloudNow(timeoutSec), as: WhimCloudSyncStatus.self)
    }

    func flushBeforeSleep(timeoutSec: Int32 = 8) throws -> String {
        try decodeCString(WhimFlushBeforeSleep(timeoutSec), as: String.self)
    }
}
