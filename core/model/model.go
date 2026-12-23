package model

import (
	"crypto/rand"
	"encoding/binary"
	"time"
)

// FieldStamps tracks last-write-wins timestamps (Unix ms) per mutable field.
type FieldStamps struct {
	Content     int64 `json:"content"`
	Pinned      int64 `json:"pinned"`
	Archived    int64 `json:"archived"`
	Deleted     int64 `json:"deleted"`
	Attachments int64 `json:"attachments"`
}

// Max returns the maximum timestamp across all tracked fields.
func (s FieldStamps) Max() int64 {
	m := s.Content
	if s.Pinned > m {
		m = s.Pinned
	}
	if s.Archived > m {
		m = s.Archived
	}
	if s.Deleted > m {
		m = s.Deleted
	}
	if s.Attachments > m {
		m = s.Attachments
	}
	return m
}

// Attachment represents a content-addressed image attached to a note.
type Attachment struct {
	ID        string `json:"id"`
	NoteID    string `json:"note_id"`
	SHA256    string `json:"sha256"`
	MIME      string `json:"mime"`
	Width     int    `json:"width"`
	Height    int    `json:"height"`
	SizeBytes int64  `json:"size_bytes"`
	SortOrder int    `json:"sort_order"`
	Deleted   bool   `json:"deleted"`
	UpdatedAt int64  `json:"updated_at"`
	LocalPath string `json:"local_path,omitempty"` // populated locally, omitted in sync
}

// Note is the core card entity in Whim.
type Note struct {
	ID          string       `json:"id"`
	ParentID    string       `json:"parent_id,omitempty"`
	Content     string       `json:"content"`
	Tags        []string     `json:"tags,omitempty"`
	Attachments []Attachment `json:"attachments,omitempty"`
	ReplyCount  int          `json:"reply_count,omitempty"`
	Pinned      bool         `json:"pinned"`
	Archived    bool         `json:"archived"`
	Deleted     bool         `json:"deleted"`
	CreatedAt   int64        `json:"created_at"`
	UpdatedAt   int64        `json:"updated_at"`
	Stamps      FieldStamps  `json:"stamps"`
}

// TagNode represents a node in the hierarchical multi-level tag tree.
type TagNode struct {
	Name     string    `json:"name"`
	FullPath string    `json:"full_path"`
	Count    int       `json:"count"`
	Children []TagNode `json:"children,omitempty"`
}

// NoteCursor represents a keyset pagination cursor ordered by (pinned DESC, created_at DESC, id DESC).
type NoteCursor struct {
	Pinned    bool   `json:"pinned"`
	CreatedAt int64  `json:"created_at"`
	ID        string `json:"id"`
}

// ListFilter controls note queries.
type ListFilter struct {
	Query              string      `json:"query,omitempty"`
	TagPrefix          string      `json:"tag_prefix,omitempty"`
	ExcludeTagPrefixes []string    `json:"exclude_tag_prefixes,omitempty"`
	DateFromMs         int64       `json:"date_from_ms,omitempty"`
	DateToMs           int64       `json:"date_to_ms,omitempty"`
	IncludeArchived    bool        `json:"include_archived,omitempty"`
	OnlyArchived       bool        `json:"only_archived,omitempty"`
	OnlyPinned         bool        `json:"only_pinned,omitempty"`
	OnlyDeleted        bool        `json:"only_deleted,omitempty"`
	OnlyUntagged       bool        `json:"only_untagged,omitempty"`
	OnlyWithImages     bool        `json:"only_with_images,omitempty"`
	ParentID           string      `json:"parent_id,omitempty"`
	IncludeReplies     bool        `json:"include_replies,omitempty"`
	Limit              int         `json:"limit,omitempty"`
	Offset             int         `json:"offset,omitempty"`
	Cursor             *NoteCursor `json:"cursor,omitempty"`
}

// TagRenameResult reports how many notes were updated by a tag rename/merge operation.
type TagRenameResult struct {
	OldTag       string `json:"old_tag"`
	NewTag       string `json:"new_tag"`
	UpdatedNotes int    `json:"updated_notes"`
}

// BackupResult reports the outcome of a local SQLite backup run.
type BackupResult struct {
	BackupPath  string `json:"backup_path"`
	BackupDir   string `json:"backup_dir"`
	BackupCount int    `json:"backup_count"`
	SizeBytes   int64  `json:"size_bytes"`
	CreatedAt   int64  `json:"created_at"`
	Skipped     bool   `json:"skipped"`
}

// BackupInfo describes a single daily backup file on disk.
type BackupInfo struct {
	Name      string `json:"name"`
	Path      string `json:"path"`
	SizeBytes int64  `json:"size_bytes"`
	ModTime   int64  `json:"mod_time"`
}

// NotePage is a paginated slice of notes with a keyset cursor for the next page.
type NotePage struct {
	Notes      []Note      `json:"notes"`
	HasMore    bool        `json:"has_more"`
	NextCursor *NoteCursor `json:"next_cursor,omitempty"`
}

// Stats holds SQL-aggregated sidebar counters and recent daily heatmap counts.
type Stats struct {
	TotalNotes  int            `json:"total_notes"`
	TotalTags   int            `json:"total_tags"`
	ActiveDays  int            `json:"active_days"`
	DailyCounts map[string]int `json:"daily_counts"`
}

// SyncPeer records per-peer pairing credentials and sync watermark locally.
type SyncPeer struct {
	PeerID      string `json:"peer_id"`
	DisplayName string `json:"display_name"`
	LastAddr    string `json:"last_addr"`
	PairCode    string `json:"pair_code,omitempty"`
	LastHeardAt int64  `json:"last_heard_at"`
	LastSyncAt  int64  `json:"last_sync_at"`
}

// DiscoveredPeerInfo describes a LAN peer returned to the UI before or after pairing.
type DiscoveredPeerInfo struct {
	PeerID      string `json:"peer_id"`
	DisplayName string `json:"display_name"`
	Addr        string `json:"addr"`
	Paired      bool   `json:"paired"`
}

// SyncExchangeRequest is sent in POST /sync/exchange.
type SyncExchangeRequest struct {
	PeerID      string       `json:"peer_id"`
	DisplayName string       `json:"display_name"`
	Since       int64        `json:"since"`
	AfterID     string       `json:"after_id,omitempty"`
	BatchLimit  int          `json:"batch_limit,omitempty"`
	SkipPull    bool         `json:"skip_pull,omitempty"`
	Notes       []Note       `json:"notes"`
	Attachments []Attachment `json:"attachments"`
	HaveBlobs   []string     `json:"have_blobs,omitempty"`
}

// SyncExchangeResponse is returned from POST /sync/exchange.
type SyncExchangeResponse struct {
	PeerID      string       `json:"peer_id"`
	DisplayName string       `json:"display_name"`
	ServerTime  int64        `json:"server_time"`
	Notes       []Note       `json:"notes"`
	Attachments []Attachment `json:"attachments"`
	WantBlobs   []string     `json:"want_blobs,omitempty"`
	HasMore     bool         `json:"has_more,omitempty"`
	NextSince   int64        `json:"next_since,omitempty"`
	NextAfterID string       `json:"next_after_id,omitempty"`
}

// PeerSyncStatus reports the latest sync outcome for one discovered LAN peer.
type PeerSyncStatus struct {
	PeerID      string `json:"peer_id"`
	DisplayName string `json:"display_name"`
	Addr        string `json:"addr"`
	Status      string `json:"status"` // "synced" | "wrong_code" | "locked" | "error"
	Message     string `json:"message,omitempty"`
}

// SyncSummary summarizes a SyncOnce execution.
type SyncSummary struct {
	PeersFound      int              `json:"peers_found"`
	PeersSynced     int              `json:"peers_synced"`
	NotesMerged     int              `json:"notes_merged"`
	BlobsDownloaded int              `json:"blobs_downloaded"`
	BlobsUploaded   int              `json:"blobs_uploaded"`
	Peers           []PeerSyncStatus `json:"peers,omitempty"`
	Errors          []string         `json:"errors,omitempty"`
}

// LivePeerStatus represents a peer's real-time verified connectivity via ping/pong.
type LivePeerStatus struct {
	PeerID      string `json:"peer_id"`
	DisplayName string `json:"display_name"`
	Addr        string `json:"addr"`
	Online      bool   `json:"online"`
	RTTMs       int64  `json:"rtt_ms"`
	LastPongAt  int64  `json:"last_pong_at"`
	LastSyncAt  int64  `json:"last_sync_at"`
	Status      string `json:"status"` // "connected" | "wrong_code" | "offline"
	Message     string `json:"message,omitempty"`
}

// CloudSyncConfig holds optional Cloudflare R2 / S3-compatible incremental cloud sync settings.
type CloudSyncConfig struct {
	Enabled            bool   `json:"enabled"`
	Endpoint           string `json:"endpoint"`
	Bucket             string `json:"bucket"`
	Region             string `json:"region"`
	Prefix             string `json:"prefix"`
	AccessKeyID        string `json:"access_key_id"`
	SecretAccessKey    string `json:"secret_access_key"`
	EncryptionKey      string `json:"encryption_key,omitempty"`
	AutoFallback       bool   `json:"auto_fallback"`
	IntervalSec        int    `json:"interval_sec"`
	HasSecretAccessKey bool   `json:"has_secret_access_key,omitempty"`
	HasEncryptionKey   bool   `json:"has_encryption_key,omitempty"`
	ProxyEnabled       bool   `json:"proxy_enabled,omitempty"`
	ProxyURL           string `json:"proxy_url,omitempty"`
}

// CloudSyncStatus reports the current state of Cloudflare R2 incremental cloud sync.
type CloudSyncStatus struct {
	Enabled         bool   `json:"enabled"`
	Configured      bool   `json:"configured"`
	Encrypted       bool   `json:"encrypted"`
	Syncing         bool   `json:"syncing"`
	LastSyncAt      int64  `json:"last_sync_at"`
	LastMode        string `json:"last_mode,omitempty"`
	LastError       string `json:"last_error,omitempty"`
	NotesMerged     int    `json:"notes_merged,omitempty"`
	BlobsDownloaded int    `json:"blobs_downloaded,omitempty"`
	BlobsUploaded   int    `json:"blobs_uploaded,omitempty"`
}

// SyncHealthStatus summarizes real-time verified sync connection state for the UI indicator.
type SyncHealthStatus struct {
	State        string           `json:"state"` // "connected" | "offline" | "unpaired" | "wrong_code"
	Connected    bool             `json:"connected"`
	OnlinePeers  int              `json:"online_peers"`
	TotalPeers   int              `json:"total_peers"`
	RTTMs        int64            `json:"rtt_ms"`
	LastPongAt   int64            `json:"last_pong_at"`
	LastSyncAt   int64            `json:"last_sync_at"`
	PeerName     string           `json:"peer_name,omitempty"`
	ErrorMessage string           `json:"error_message,omitempty"`
	Peers        []LivePeerStatus `json:"peers,omitempty"`
	Cloud        *CloudSyncStatus `json:"cloud,omitempty"`
}

// StorageCleanupResult reports orphan image blobs inspected or removed during cleanup.
type StorageCleanupResult struct {
	RemovedFiles int   `json:"removed_files"`
	FreedBytes   int64 `json:"freed_bytes"`
}

const crockford = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"

// NewULID generates a lexicographically sortable 26-char ULID.
func NewULID() string {
	return NewULIDAt(time.Now().UnixMilli())
}

// NewULIDAt generates a ULID with a specific millisecond timestamp.
func NewULIDAt(ms int64) string {
	var b [16]byte
	if ms < 0 {
		ms = 0
	}
	u := uint64(ms)
	b[0] = byte(u >> 40)
	b[1] = byte(u >> 32)
	b[2] = byte(u >> 24)
	b[3] = byte(u >> 16)
	b[4] = byte(u >> 8)
	b[5] = byte(u)
	_, _ = rand.Read(b[6:])

	var out [26]byte
	// 48-bit timestamp -> 10 chars
	out[0] = crockford[(b[0]&224)>>5]
	out[1] = crockford[b[0]&31]
	out[2] = crockford[(b[1]&248)>>3]
	out[3] = crockford[((b[1]&7)<<2)|((b[2]&192)>>6)]
	out[4] = crockford[(b[2]&62)>>1]
	out[5] = crockford[((b[2]&1)<<4)|((b[3]&240)>>4)]
	out[6] = crockford[((b[3]&15)<<1)|((b[4]&128)>>7)]
	out[7] = crockford[(b[4]&124)>>2]
	out[8] = crockford[((b[4]&3)<<3)|((b[5]&224)>>5)]
	out[9] = crockford[b[5]&31]

	// 80-bit entropy -> 16 chars
	hi := binary.BigEndian.Uint64(b[6:14])
	lo := uint16(b[14])<<8 | uint16(b[15])
	out[10] = crockford[(hi>>59)&31]
	out[11] = crockford[(hi>>54)&31]
	out[12] = crockford[(hi>>49)&31]
	out[13] = crockford[(hi>>44)&31]
	out[14] = crockford[(hi>>39)&31]
	out[15] = crockford[(hi>>34)&31]
	out[16] = crockford[(hi>>29)&31]
	out[17] = crockford[(hi>>24)&31]
	out[18] = crockford[(hi>>19)&31]
	out[19] = crockford[(hi>>14)&31]
	out[20] = crockford[(hi>>9)&31]
	out[21] = crockford[(hi>>4)&31]
	out[22] = crockford[((hi&15)<<1)|uint64((lo>>15)&1)]
	out[23] = crockford[(lo>>10)&31]
	out[24] = crockford[(lo>>5)&31]
	out[25] = crockford[lo&31]
	return string(out[:])
}
