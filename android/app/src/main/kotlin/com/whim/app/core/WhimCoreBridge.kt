package com.whim.app.core

import android.content.Context
import android.os.Build
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import mobile.Mobile
import java.io.File

/**
 * Thread-safe Kotlin bridge to the embedded Go core library (whimcore.aar).
 */
object WhimCoreBridge {
    private val json = Json {
        ignoreUnknownKeys = true
        encodeDefaults = false
    }

    private val jsonWithDefaults = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
    }

    @Volatile
    private var initialized = false

    @Volatile
    private var appContext: Context? = null

    fun ensureInit(context: Context) {
        val appCtx = context.applicationContext
        appContext = appCtx
        if (initialized) {
            refreshBroadcastAddrs(appCtx)
            return
        }
        synchronized(this) {
            if (initialized) return
            val dataDir = File(appCtx.filesDir, "whim_data").apply { mkdirs() }
            val deviceName = "${Build.MANUFACTURER} ${Build.MODEL}".trim()
            Mobile.init(dataDir.absolutePath, deviceName)
            initialized = true
        }
        refreshBroadcastAddrs(appCtx)
        if (LocalNetworkPermission.isGranted(appCtx)) {
            runCatching { Mobile.startPeerServer(8788L) }
        }
    }

    fun refreshBroadcastAddrs(context: Context? = appContext) {
        val ctx = context?.applicationContext ?: return
        runCatching {
            val addrs = LocalNetworkHelper.getWifiBroadcastAddrs(ctx)
            Mobile.setBroadcastAddrs(json.encodeToString(addrs))
        }
    }

    suspend fun saveBlob(bytes: ByteArray, mime: String): SavedBlob = withContext(Dispatchers.IO) {
        val raw = Mobile.saveBlob(bytes, mime)
        json.decodeFromString(raw)
    }

    suspend fun createNote(content: String, attachments: List<WhimAttachment> = emptyList()): WhimNote =
        withContext(Dispatchers.IO) {
            val attJson = if (attachments.isEmpty()) "[]" else json.encodeToString(attachments)
            val raw = Mobile.createNote(content, attJson)
            json.decodeFromString(raw)
        }

    suspend fun updateNote(
        id: String,
        content: String? = null,
        pinned: Boolean? = null,
        archived: Boolean? = null,
        deleted: Boolean? = null,
        attachments: List<WhimAttachment>? = null
    ): WhimNote = withContext(Dispatchers.IO) {
        val patch = buildJsonObject {
            put("id", id)
            content?.let { put("content", it) }
            pinned?.let { put("pinned", it) }
            archived?.let { put("archived", it) }
            deleted?.let { put("deleted", it) }
            if (attachments != null) {
                put("attachments", json.parseToJsonElement(json.encodeToString(attachments)))
            }
        }
        val raw = Mobile.updateNote(patch.toString())
        json.decodeFromString(raw)
    }

    suspend fun listNotes(filter: WhimListFilter = WhimListFilter()): List<WhimNote> =
        withContext(Dispatchers.IO) {
            val raw = Mobile.listNotes(json.encodeToString(filter))
            json.decodeFromString(raw)
        }

    suspend fun listNotesPage(filter: WhimListFilter = WhimListFilter()): WhimNotePage =
        withContext(Dispatchers.IO) {
            val raw = Mobile.listNotesPage(json.encodeToString(filter))
            json.decodeFromString(raw)
        }

    suspend fun getNote(id: String): WhimNote = withContext(Dispatchers.IO) {
        val raw = Mobile.getNote(id)
        json.decodeFromString(raw)
    }

    suspend fun getStats(days: Int = 90): WhimStats = withContext(Dispatchers.IO) {
        val raw = Mobile.getStats(days.toLong())
        json.decodeFromString(raw)
    }

    suspend fun listRandomNotes(query: String = "", limit: Int = 12): List<WhimNote> =
        withContext(Dispatchers.IO) {
            val raw = Mobile.listRandomNotes(query, limit.toLong())
            json.decodeFromString(raw)
        }

    suspend fun listTodayNotes(): List<WhimNote> = withContext(Dispatchers.IO) {
        val raw = Mobile.listTodayNotes()
        json.decodeFromString(raw)
    }

    fun countTodayNotesBlocking(): Int = Mobile.countTodayNotes().toInt()

    suspend fun listTagTree(): List<WhimTagNode> = withContext(Dispatchers.IO) {
        val raw = Mobile.listTagTree()
        json.decodeFromString(raw)
    }

    fun startPeerServer(port: Int = 8788, acquireMulticastLock: Boolean = true): Int {
        appContext?.let { ctx ->
            refreshBroadcastAddrs(ctx)
            if (acquireMulticastLock) {
                LocalNetworkHelper.acquireMulticastLock(ctx)
            }
        }
        return Mobile.startPeerServer(port.toLong()).toInt()
    }

    fun releaseMulticastLock() {
        LocalNetworkHelper.releaseMulticastLock()
    }

    fun stopPeerServer() {
        runCatching { Mobile.stopPeerServer() }
        LocalNetworkHelper.releaseMulticastLock()
    }

    suspend fun syncOnce(timeoutSec: Int = 8): WhimSyncSummary = withContext(Dispatchers.IO) {
        refreshBroadcastAddrs()
        val raw = Mobile.syncOnce(timeoutSec.toLong())
        json.decodeFromString(raw)
    }

    suspend fun checkSyncHealth(activeProbe: Boolean = false): WhimSyncHealthStatus = withContext(Dispatchers.IO) {
        val raw = Mobile.checkSyncHealth(activeProbe)
        json.decodeFromString(raw)
    }

    suspend fun waitForChange(timeoutSec: Int = 25): Boolean = withContext(Dispatchers.IO) {
        runCatching { Mobile.waitForChange(timeoutSec.toLong()) }.getOrDefault(false)
    }

    fun reconnectEvents() {
        runCatching { Mobile.reconnectEvents() }
    }

    fun dataVersion(): Long = runCatching { Mobile.dataVersion() }.getOrDefault(0L)

    fun syncOnceBlocking(timeoutSec: Int = 8): WhimSyncSummary {
        refreshBroadcastAddrs()
        val raw = Mobile.syncOnce(timeoutSec.toLong())
        return json.decodeFromString(raw)
    }

    fun getPairCode(): String = Mobile.getPairCode()

    fun setPairCode(code: String): String = Mobile.setPairCode(code)

    fun regeneratePairCode(): String = Mobile.regeneratePairCode()

    fun setManualPeers(addrs: List<String>) {
        Mobile.setManualPeers(json.encodeToString(addrs))
    }

    suspend fun discoverLAN(): List<WhimDiscoveredPeer> = withContext(Dispatchers.IO) {
        refreshBroadcastAddrs()
        val raw = Mobile.discoverLAN()
        json.decodeFromString(raw)
    }

    fun getDisplayLocalAddr(port: Int = 8788): String {
        val ip = appContext?.let { LocalNetworkHelper.getWifiLocalIp(it) }.orEmpty()
        if (ip.isNotEmpty()) return "$ip:$port"
        return getLocalAddr()
    }

    suspend fun pairAndSync(addr: String, remoteCode: String): WhimSyncSummary = withContext(Dispatchers.IO) {
        val raw = Mobile.pairAndSync(addr, remoteCode)
        json.decodeFromString(raw)
    }

    suspend fun listPairedPeers(): List<WhimSyncPeer> = withContext(Dispatchers.IO) {
        val raw = Mobile.listPairedPeers()
        json.decodeFromString(raw)
    }

    suspend fun removePairedPeer(peerId: String) = withContext(Dispatchers.IO) {
        Mobile.removePairedPeer(peerId)
    }

    suspend fun cleanupOrphanBlobs(minAgeSec: Int = 0, dryRun: Boolean = false): WhimStorageCleanupResult =
        withContext(Dispatchers.IO) {
            val raw = Mobile.cleanupOrphanBlobs(minAgeSec.toLong(), dryRun)
            json.decodeFromString(raw)
        }

    suspend fun createReply(
        parentId: String,
        content: String,
        attachments: List<WhimAttachment> = emptyList()
    ): WhimNote = withContext(Dispatchers.IO) {
        val attJson = if (attachments.isEmpty()) "[]" else json.encodeToString(attachments)
        val raw = Mobile.createReply(parentId, content, attJson)
        json.decodeFromString(raw)
    }

    suspend fun listReplies(parentId: String): List<WhimNote> = withContext(Dispatchers.IO) {
        val raw = Mobile.listReplies(parentId)
        json.decodeFromString(raw)
    }

    suspend fun purgeNote(id: String) = withContext(Dispatchers.IO) {
        Mobile.purgeNote(id)
    }

    suspend fun purgeOldDeleted(days: Int = 30): Long = withContext(Dispatchers.IO) {
        Mobile.purgeOldDeleted(days.toLong())
    }

    suspend fun renameTag(oldPrefix: String, newPrefix: String): WhimTagRenameResult =
        withContext(Dispatchers.IO) {
            val raw = Mobile.renameTag(oldPrefix, newPrefix)
            json.decodeFromString(raw)
        }

    suspend fun backupDatabase(keepDays: Int = 7, force: Boolean = false): WhimBackupResult = withContext(Dispatchers.IO) {
        val raw = Mobile.backupDatabase(keepDays.toLong(), force)
        json.decodeFromString(raw)
    }

    suspend fun listBackups(): List<WhimBackupInfo> = withContext(Dispatchers.IO) {
        val raw = Mobile.listBackups()
        json.decodeFromString(raw)
    }

    fun getLocalAddr(): String = runCatching { Mobile.getLocalAddr() }.getOrDefault("")

    suspend fun getCloudSyncConfig(): WhimCloudSyncConfig = withContext(Dispatchers.IO) {
        val raw = Mobile.getCloudSyncConfig()
        json.decodeFromString(raw)
    }

    suspend fun saveCloudSyncConfig(config: WhimCloudSyncConfig): WhimCloudSyncConfig = withContext(Dispatchers.IO) {
        val raw = Mobile.saveCloudSyncConfig(jsonWithDefaults.encodeToString(config))
        json.decodeFromString(raw)
    }

    suspend fun testCloudSync(config: WhimCloudSyncConfig) = withContext(Dispatchers.IO) {
        Mobile.testCloudSync(jsonWithDefaults.encodeToString(config))
    }

    suspend fun syncCloudNow(timeoutSec: Int = 30): WhimSyncSummary = withContext(Dispatchers.IO) {
        val raw = Mobile.syncCloudNow(timeoutSec.toLong())
        json.decodeFromString(raw)
    }

    suspend fun flushBeforeSleep(timeoutSec: Int = 8) = withContext(Dispatchers.IO) {
        Mobile.flushBeforeSleep(timeoutSec.toLong())
    }

    fun encodeCloudConfig(config: WhimCloudSyncConfig): String = jsonWithDefaults.encodeToString(config)

    fun decodeCloudConfig(raw: String): WhimCloudSyncConfig? =
        runCatching { json.decodeFromString<WhimCloudSyncConfig>(raw) }.getOrNull()

    fun encodeAttachments(attachments: List<WhimAttachment>): String =
        if (attachments.isEmpty()) "[]" else json.encodeToString(attachments)

    fun decodeAttachments(raw: String?): List<WhimAttachment> =
        if (raw.isNullOrBlank()) emptyList()
        else runCatching { json.decodeFromString<List<WhimAttachment>>(raw) }.getOrDefault(emptyList())
}
