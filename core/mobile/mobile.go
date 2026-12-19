package mobile

import (
	"encoding/json"
	"errors"
	"sync"

	"whim/core/engine"
	"whim/core/model"
	whimsync "whim/core/sync"
)

var (
	mu  sync.Mutex
	eng *engine.Engine
)

// Init opens the local SQLite database and initializes the Whim core engine.
func Init(dataDir, displayName string) error {
	mu.Lock()
	defer mu.Unlock()
	if eng != nil {
		return nil
	}
	e, err := engine.Open(dataDir, displayName)
	if err != nil {
		return err
	}
	eng = e
	return nil
}

// Close shuts down networking and closes SQLite.
func Close() error {
	mu.Lock()
	defer mu.Unlock()
	if eng == nil {
		return nil
	}
	err := eng.Close()
	eng = nil
	return err
}

func requireEngine() (*engine.Engine, error) {
	mu.Lock()
	defer mu.Unlock()
	if eng == nil {
		return nil, errors.New("whim core not initialized")
	}
	return eng, nil
}

// SaveBlob saves raw image bytes and returns JSON {"sha256":..., "local_path":..., "size_bytes":...}.
func SaveBlob(data []byte, mime string) (string, error) {
	e, err := requireEngine()
	if err != nil {
		return "", err
	}
	hash, path, size, err := e.Store.SaveBlob(data, mime)
	if err != nil {
		return "", err
	}
	b, err := json.Marshal(map[string]any{
		"sha256":     hash,
		"local_path": path,
		"size_bytes": size,
		"mime":       mime,
	})
	return string(b), err
}

// CreateNote creates a new note. attachmentsJSON is optional JSON array of model.Attachment.
func CreateNote(content, attachmentsJSON string) (string, error) {
	e, err := requireEngine()
	if err != nil {
		return "", err
	}
	var atts []model.Attachment
	if attachmentsJSON != "" && attachmentsJSON != "[]" {
		if err := json.Unmarshal([]byte(attachmentsJSON), &atts); err != nil {
			return "", err
		}
	}
	note, err := e.Store.CreateNote(content, atts)
	if err != nil {
		return "", err
	}
	e.Peer.NotifyLocalWrite()
	b, err := json.Marshal(note)
	return string(b), err
}

// UpdateNote updates note fields; pass empty/unchanged via JSON payload:
// {"id":"...", "content":"...", "pinned":true, "archived":false, "deleted":false, "attachments":[...]}
func UpdateNote(patchJSON string) (string, error) {
	e, err := requireEngine()
	if err != nil {
		return "", err
	}
	var p struct {
		ID          string             `json:"id"`
		Content     *string            `json:"content"`
		Pinned      *bool              `json:"pinned"`
		Archived    *bool              `json:"archived"`
		Deleted     *bool              `json:"deleted"`
		Attachments []model.Attachment `json:"attachments"`
	}
	if err := json.Unmarshal([]byte(patchJSON), &p); err != nil {
		return "", err
	}
	note, err := e.Store.UpdateNoteWithAttachments(p.ID, p.Content, p.Pinned, p.Archived, p.Deleted, p.Attachments)
	if err != nil {
		return "", err
	}
	e.Peer.NotifyLocalWrite()
	b, err := json.Marshal(note)
	return string(b), err
}

// GetNote fetches a single note by ID as JSON model.Note.
func GetNote(id string) (string, error) {
	e, err := requireEngine()
	if err != nil {
		return "", err
	}
	note, err := e.Store.GetNote(id)
	if err != nil {
		return "", err
	}
	b, err := json.Marshal(note)
	return string(b), err
}

// ListNotes queries notes with optional JSON model.ListFilter and returns JSON array.
func ListNotes(filterJSON string) (string, error) {
	e, err := requireEngine()
	if err != nil {
		return "", err
	}
	var f model.ListFilter
	if filterJSON != "" {
		if err := json.Unmarshal([]byte(filterJSON), &f); err != nil {
			return "", err
		}
	}
	notes, err := e.Store.ListNotes(f)
	if err != nil {
		return "", err
	}
	if notes == nil {
		notes = []model.Note{}
	}
	b, err := json.Marshal(notes)
	return string(b), err
}

// ListNotesPage queries notes with keyset pagination and returns JSON model.NotePage.
func ListNotesPage(filterJSON string) (string, error) {
	e, err := requireEngine()
	if err != nil {
		return "", err
	}
	var f model.ListFilter
	if filterJSON != "" {
		if err := json.Unmarshal([]byte(filterJSON), &f); err != nil {
			return "", err
		}
	}
	page, err := e.Store.ListNotesPage(f)
	if err != nil {
		return "", err
	}
	if page.Notes == nil {
		page.Notes = []model.Note{}
	}
	b, err := json.Marshal(page)
	return string(b), err
}

// GetStats returns SQL-aggregated sidebar totals and daily heatmap counts as JSON.
func GetStats(days int) (string, error) {
	e, err := requireEngine()
	if err != nil {
		return "", err
	}
	stats, err := e.Store.GetStats(days)
	if err != nil {
		return "", err
	}
	b, err := json.Marshal(stats)
	return string(b), err
}

// ListRandomNotes returns up to limit randomly sampled active notes as JSON array.
func ListRandomNotes(query string, limit int) (string, error) {
	e, err := requireEngine()
	if err != nil {
		return "", err
	}
	notes, err := e.Store.ListRandomNotes(query, limit)
	if err != nil {
		return "", err
	}
	if notes == nil {
		notes = []model.Note{}
	}
	b, err := json.Marshal(notes)
	return string(b), err
}

// ListTodayNotes returns today's notes as JSON array (for Daily Review).
func ListTodayNotes() (string, error) {
	e, err := requireEngine()
	if err != nil {
		return "", err
	}
	notes, err := e.ListTodayNotes()
	if err != nil {
		return "", err
	}
	if notes == nil {
		notes = []model.Note{}
	}
	b, err := json.Marshal(notes)
	return string(b), err
}

// CountTodayNotes returns the number of active notes created today.
func CountTodayNotes() (int, error) {
	e, err := requireEngine()
	if err != nil {
		return 0, err
	}
	return e.CountTodayNotes()
}

// ListTagTree returns the hierarchical tag tree as JSON array.
func ListTagTree() (string, error) {
	e, err := requireEngine()
	if err != nil {
		return "", err
	}
	tree, err := e.Store.ListTagTree()
	if err != nil {
		return "", err
	}
	if tree == nil {
		tree = []model.TagNode{}
	}
	b, err := json.Marshal(tree)
	return string(b), err
}

// StartPeerServer starts the local HTTP + UDP discovery peer server (idempotent).
func StartPeerServer(port int) (int, error) {
	e, err := requireEngine()
	if err != nil {
		return 0, err
	}
	if port <= 0 {
		port = whimsync.DefaultHTTPPort
	}
	return e.Peer.StartServer(port, true)
}

// StopPeerServer stops the local peer server.
func StopPeerServer() error {
	e, err := requireEngine()
	if err != nil {
		return err
	}
	return e.Peer.StopServer()
}

// SyncOnce runs a single LAN discovery + bidirectional sync pass across all paired peers.
func SyncOnce(timeoutSec int) (string, error) {
	e, err := requireEngine()
	if err != nil {
		return "", err
	}
	summary := e.SyncOnce(timeoutSec)
	b, err := json.Marshal(summary)
	return string(b), err
}

// CheckSyncHealth returns JSON model.SyncHealthStatus verified by real ping/pong round-trips.
func CheckSyncHealth(activeProbe bool) (string, error) {
	e, err := requireEngine()
	if err != nil {
		return "", err
	}
	status := e.CheckSyncHealth(activeProbe)
	b, err := json.Marshal(status)
	return string(b), err
}

// WaitForChange blocks until a real-time SSE push or incoming sync change occurs (or timeoutSec elapses).
func WaitForChange(timeoutSec int) (bool, error) {
	e, err := requireEngine()
	if err != nil {
		return false, err
	}
	return e.Peer.WaitForChange(timeoutSec), nil
}

// ReconnectEvents drops any stale/half-open SSE stream and immediately reconnects.
func ReconnectEvents() error {
	e, err := requireEngine()
	if err != nil {
		return err
	}
	e.Peer.ReconnectEvents()
	return nil
}

// DataVersion returns a monotonically increasing version bumped on every local write or remote merge.
func DataVersion() (int64, error) {
	e, err := requireEngine()
	if err != nil {
		return 0, err
	}
	return e.Peer.DataVersion(), nil
}

// GetPairCode returns the 6-digit pairing code of this library.
func GetPairCode() (string, error) {
	e, err := requireEngine()
	if err != nil {
		return "", err
	}
	return e.Peer.PairCode(), nil
}

// SetPairCode adopts another device's 6-digit pairing code so both devices share the same note library.
func SetPairCode(code string) (string, error) {
	e, err := requireEngine()
	if err != nil {
		return "", err
	}
	return e.SetPairCode(code)
}

// RegeneratePairCode generates a fresh random 6-digit pairing code.
func RegeneratePairCode() (string, error) {
	e, err := requireEngine()
	if err != nil {
		return "", err
	}
	return e.RegeneratePairCode()
}

// SetManualPeers stores optional fallback host:port addresses when UDP broadcast is blocked.
func SetManualPeers(addrsJSON string) error {
	e, err := requireEngine()
	if err != nil {
		return err
	}
	var addrs []string
	if addrsJSON != "" {
		if err := json.Unmarshal([]byte(addrsJSON), &addrs); err != nil {
			return err
		}
	}
	return e.SetManualPeers(addrs)
}

// SetBroadcastAddrs registers platform-supplied IPv4 directed broadcast addresses (JSON array)
// so LAN discovery still reaches Wi-Fi peers on Android versions where net.Interfaces() is restricted.
func SetBroadcastAddrs(addrsJSON string) error {
	var addrs []string
	if addrsJSON != "" {
		if err := json.Unmarshal([]byte(addrsJSON), &addrs); err != nil {
			return err
		}
	}
	whimsync.SetExtraBroadcastAddrs(addrs)
	return nil
}

// DiscoverLAN scans the local Wi-Fi network and returns JSON array of DiscoveredPeerInfo.
func DiscoverLAN() (string, error) {
	e, err := requireEngine()
	if err != nil {
		return "", err
	}
	peers, err := e.DiscoverLAN()
	if err != nil {
		return "", err
	}
	if peers == nil {
		peers = []model.DiscoveredPeerInfo{}
	}
	b, err := json.Marshal(peers)
	return string(b), err
}

// PairAndSync pairs with a remote peer using THAT peer's 6-digit code and saves it.
func PairAndSync(addr, remoteCode string) (string, error) {
	e, err := requireEngine()
	if err != nil {
		return "", err
	}
	res, err := e.PairAndSync(addr, remoteCode)
	if err != nil {
		return "", err
	}
	b, err := json.Marshal(res)
	return string(b), err
}

// ListPairedPeers returns JSON array of already paired remote devices.
func ListPairedPeers() (string, error) {
	e, err := requireEngine()
	if err != nil {
		return "", err
	}
	peers, err := e.ListPairedPeers()
	if err != nil {
		return "", err
	}
	if peers == nil {
		peers = []model.SyncPeer{}
	}
	b, err := json.Marshal(peers)
	return string(b), err
}

// RemovePairedPeer removes a paired remote device by peerID.
func RemovePairedPeer(peerID string) error {
	e, err := requireEngine()
	if err != nil {
		return err
	}
	return e.RemovePairedPeer(peerID)
}

// ExportMarkdown exports matching notes to outDir and returns JSON export.Result.
func ExportMarkdown(filterJSON, outDir string) (string, error) {
	e, err := requireEngine()
	if err != nil {
		return "", err
	}
	var f model.ListFilter
	if filterJSON != "" {
		if err := json.Unmarshal([]byte(filterJSON), &f); err != nil {
			return "", err
		}
	}
	res, err := e.ExportMarkdown(f, outDir)
	if err != nil {
		return "", err
	}
	b, err := json.Marshal(res)
	return string(b), err
}

// CleanupOrphanBlobs inspects (dryRun=true) or deletes (dryRun=false) unreferenced image blobs
// older than minAgeSec seconds and checkpoints the SQLite WAL file.
func CleanupOrphanBlobs(minAgeSec int, dryRun bool) (string, error) {
	e, err := requireEngine()
	if err != nil {
		return "", err
	}
	res, err := e.Store.CleanupOrphanBlobs(minAgeSec, dryRun)
	if err != nil {
		return "", err
	}
	b, err := json.Marshal(res)
	return string(b), err
}

// CreateReply creates a new thread reply attached to parentID.
func CreateReply(parentID, content, attachmentsJSON string) (string, error) {
	e, err := requireEngine()
	if err != nil {
		return "", err
	}
	var atts []model.Attachment
	if attachmentsJSON != "" && attachmentsJSON != "[]" {
		if err := json.Unmarshal([]byte(attachmentsJSON), &atts); err != nil {
			return "", err
		}
	}
	note, err := e.Store.CreateReply(parentID, content, atts)
	if err != nil {
		return "", err
	}
	e.Peer.NotifyLocalWrite()
	b, err := json.Marshal(note)
	return string(b), err
}

// ListReplies returns chronological active replies for parentID as JSON array.
func ListReplies(parentID string) (string, error) {
	e, err := requireEngine()
	if err != nil {
		return "", err
	}
	replies, err := e.Store.ListReplies(parentID)
	if err != nil {
		return "", err
	}
	if replies == nil {
		replies = []model.Note{}
	}
	b, err := json.Marshal(replies)
	return string(b), err
}

// PurgeNote permanently deletes a single soft-deleted note from SQLite.
func PurgeNote(id string) error {
	e, err := requireEngine()
	if err != nil {
		return err
	}
	return e.Store.PurgeNote(id)
}

// PurgeOldDeleted permanently removes soft-deleted notes older than olderThanDays (<=0 empties trash).
func PurgeOldDeleted(olderThanDays int) (int, error) {
	e, err := requireEngine()
	if err != nil {
		return 0, err
	}
	return e.Store.PurgeOldDeleted(olderThanDays)
}

// RenameTag atomically renames or merges #oldPrefix (and subtags) to #newPrefix across all active notes.
func RenameTag(oldPrefix, newPrefix string) (string, error) {
	e, err := requireEngine()
	if err != nil {
		return "", err
	}
	res, err := e.Store.RenameTag(oldPrefix, newPrefix)
	if err != nil {
		return "", err
	}
	if res.UpdatedNotes > 0 {
		e.Peer.NotifyLocalWrite()
	}
	b, err := json.Marshal(res)
	return string(b), err
}

// BackupDatabase creates a WAL-safe daily SQLite snapshot and keeps the newest keepDays snapshots.
func BackupDatabase(keepDays int, force bool) (string, error) {
	e, err := requireEngine()
	if err != nil {
		return "", err
	}
	res, err := e.Store.BackupDatabase("", keepDays, force)
	if err != nil {
		return "", err
	}
	b, err := json.Marshal(res)
	return string(b), err
}

// ListBackups returns JSON array of existing daily backup snapshots.
func ListBackups() (string, error) {
	e, err := requireEngine()
	if err != nil {
		return "", err
	}
	items, err := e.Store.ListBackups("")
	if err != nil {
		return "", err
	}
	b, err := json.Marshal(items)
	return string(b), err
}

// GetLocalAddr returns this device's LAN IP:port (e.g. "192.168.5.111:8788") for QR-code pairing.
func GetLocalAddr() (string, error) {
	e, err := requireEngine()
	if err != nil {
		return "", err
	}
	return e.Peer.LocalLANAddr(), nil
}

// GetCloudSyncConfig returns JSON model.CloudSyncConfig.
func GetCloudSyncConfig() (string, error) {
	e, err := requireEngine()
	if err != nil {
		return "", err
	}
	cfg := e.GetCloudSyncConfig()
	b, err := json.Marshal(cfg)
	return string(b), err
}

// SaveCloudSyncConfig saves JSON model.CloudSyncConfig and returns the normalized config JSON.
func SaveCloudSyncConfig(configJSON string) (string, error) {
	e, err := requireEngine()
	if err != nil {
		return "", err
	}
	var cfg model.CloudSyncConfig
	if err := json.Unmarshal([]byte(configJSON), &cfg); err != nil {
		return "", err
	}
	saved, err := e.SaveCloudSyncConfig(cfg)
	if err != nil {
		return "", err
	}
	b, err := json.Marshal(saved)
	return string(b), err
}

// TestCloudSync verifies R2 credentials and bucket read/write access.
func TestCloudSync(configJSON string) error {
	e, err := requireEngine()
	if err != nil {
		return err
	}
	var cfg model.CloudSyncConfig
	if err := json.Unmarshal([]byte(configJSON), &cfg); err != nil {
		return err
	}
	return e.TestCloudSync(cfg)
}

// SyncCloudNow runs an immediate bidirectional incremental sync with Cloudflare R2.
func SyncCloudNow(timeoutSec int) (string, error) {
	e, err := requireEngine()
	if err != nil {
		return "", err
	}
	summary, err := e.SyncCloudNow(timeoutSec)
	if err != nil {
		return "", err
	}
	b, err := json.Marshal(summary)
	return string(b), err
}

// FlushBeforeSleep pushes pending local writes to R2 before system sleep or app backgrounding.
func FlushBeforeSleep(timeoutSec int) error {
	e, err := requireEngine()
	if err != nil {
		return err
	}
	return e.FlushBeforeSleep(timeoutSec)
}
