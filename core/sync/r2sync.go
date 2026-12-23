package sync

import (
	"bytes"
	"compress/gzip"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"whim/core/model"
)

const (
	metaCloudSyncConfig = "whim.cloud_sync_config"
	metaCloudSyncState  = "whim.cloud_sync_state"
	cloudCompactEvery   = 50
	cloudMagicHeader    = "WHM1"
	defaultCloudProxyURL = "127.0.0.1:7890"
)

type r2DeltaPayload struct {
	Version     int                `json:"v"`
	PeerID      string             `json:"peer_id"`
	DisplayName string             `json:"display_name,omitempty"`
	CreatedAt   int64              `json:"created_at"`
	IsSnapshot  bool               `json:"is_snapshot,omitempty"`
	Notes       []model.Note       `json:"notes,omitempty"`
	Attachments []model.Attachment `json:"attachments,omitempty"`
}

type r2BlobEnvelope struct {
	MIME string `json:"mime"`
	Data []byte `json:"data"`
}

type r2LocalState struct {
	LastPushAt         int64             `json:"last_push_at"`
	LastSyncAt         int64             `json:"last_sync_at"`
	LastMode           string            `json:"last_mode,omitempty"`
	LastError          string            `json:"last_error,omitempty"`
	LocalDirtyAt       int64             `json:"local_dirty_at"`
	DeltasSinceCompact int               `json:"deltas_since_compact"`
	RemoteCursors      map[string]string `json:"remote_cursors,omitempty"`
	RemoteSnapshots    map[string]int64  `json:"remote_snapshots,omitempty"`
	LastNotesMerged    int               `json:"last_notes_merged,omitempty"`
	LastBlobsDown      int               `json:"last_blobs_down,omitempty"`
	LastBlobsUp        int               `json:"last_blobs_up,omitempty"`
}

func defaultCloudSyncConfig() model.CloudSyncConfig {
	return model.CloudSyncConfig{
		Region:       "auto",
		Prefix:       "whim",
		AutoFallback: true,
		IntervalSec:  300,
		ProxyURL:     defaultCloudProxyURL,
	}
}

func normalizeCloudSyncConfig(cfg model.CloudSyncConfig) model.CloudSyncConfig {
	cfg.Endpoint = strings.TrimRight(strings.TrimSpace(cfg.Endpoint), "/")
	cfg.Bucket = strings.Trim(strings.TrimSpace(cfg.Bucket), "/")
	cfg.Region = strings.TrimSpace(cfg.Region)
	if cfg.Region == "" {
		cfg.Region = "auto"
	}
	cfg.Prefix = strings.Trim(strings.TrimSpace(cfg.Prefix), "/")
	if cfg.Prefix == "" {
		cfg.Prefix = "whim"
	}
	cfg.AccessKeyID = strings.TrimSpace(cfg.AccessKeyID)
	cfg.SecretAccessKey = strings.TrimSpace(cfg.SecretAccessKey)
	cfg.EncryptionKey = strings.TrimSpace(cfg.EncryptionKey)
	cfg.ProxyURL = strings.TrimSpace(cfg.ProxyURL)
	if cfg.ProxyURL == "" {
		cfg.ProxyURL = defaultCloudProxyURL
	}
	if cfg.IntervalSec <= 0 {
		cfg.IntervalSec = 300
	}
	if cfg.IntervalSec < 30 {
		cfg.IntervalSec = 30
	}
	cfg.HasSecretAccessKey = cfg.SecretAccessKey != ""
	cfg.HasEncryptionKey = cfg.EncryptionKey != ""
	return cfg
}

func activeCloudProxyURL(cfg model.CloudSyncConfig) string {
	if !cfg.ProxyEnabled {
		return ""
	}
	return cfg.ProxyURL
}

func isCloudConfigured(cfg model.CloudSyncConfig) bool {
	return cfg.Endpoint != "" && cfg.Bucket != "" && cfg.AccessKeyID != "" && cfg.SecretAccessKey != ""
}

func (p *Peer) loadCloudConfig() model.CloudSyncConfig {
	cfg := defaultCloudSyncConfig()
	if raw, err := p.store.GetMeta(metaCloudSyncConfig); err == nil && strings.TrimSpace(raw) != "" {
		_ = json.Unmarshal([]byte(raw), &cfg)
	}
	return normalizeCloudSyncConfig(cfg)
}

func (p *Peer) loadCloudState() r2LocalState {
	st := r2LocalState{
		RemoteCursors:   make(map[string]string),
		RemoteSnapshots: make(map[string]int64),
	}
	if raw, err := p.store.GetMeta(metaCloudSyncState); err == nil && strings.TrimSpace(raw) != "" {
		_ = json.Unmarshal([]byte(raw), &st)
	}
	if st.RemoteCursors == nil {
		st.RemoteCursors = make(map[string]string)
	}
	if st.RemoteSnapshots == nil {
		st.RemoteSnapshots = make(map[string]int64)
	}
	return st
}

func (p *Peer) saveCloudState(st r2LocalState) {
	if b, err := json.Marshal(st); err == nil {
		_ = p.store.SetMeta(metaCloudSyncState, string(b))
	}
}

// GetCloudSyncConfig returns the stored Cloudflare R2 sync configuration.
func (p *Peer) GetCloudSyncConfig() model.CloudSyncConfig {
	p.cloudMu.Lock()
	defer p.cloudMu.Unlock()
	return p.loadCloudConfig()
}

// SaveCloudSyncConfig validates and saves the Cloudflare R2 sync configuration.
func (p *Peer) SaveCloudSyncConfig(cfg model.CloudSyncConfig) (model.CloudSyncConfig, error) {
	p.cloudMu.Lock()
	defer p.cloudMu.Unlock()

	existing := p.loadCloudConfig()
	if strings.TrimSpace(cfg.SecretAccessKey) == "" && cfg.HasSecretAccessKey &&
		strings.TrimRight(strings.TrimSpace(cfg.Endpoint), "/") == existing.Endpoint &&
		strings.Trim(strings.TrimSpace(cfg.Bucket), "/") == existing.Bucket &&
		strings.TrimSpace(cfg.AccessKeyID) == existing.AccessKeyID {
		cfg.SecretAccessKey = existing.SecretAccessKey
	}
	if strings.TrimSpace(cfg.EncryptionKey) == "" && cfg.HasEncryptionKey {
		cfg.EncryptionKey = existing.EncryptionKey
	}
	cfg = normalizeCloudSyncConfig(cfg)

	if cfg.ProxyEnabled {
		if _, err := parseProxyURL(cfg.ProxyURL); err != nil {
			return cfg, err
		}
	}

	if cfg.Enabled && !isCloudConfigured(cfg) {
		return cfg, errors.New("请完整填写 Endpoint、Bucket、Access Key ID 和 Secret Access Key 后再启用云端同步")
	}

	b, err := json.Marshal(cfg)
	if err != nil {
		return cfg, err
	}
	if err := p.store.SetMeta(metaCloudSyncConfig, string(b)); err != nil {
		return cfg, err
	}

	// If bucket or prefix changed, reset local cloud cursors so we do a clean incremental sync on the new location.
	if existing.Endpoint != cfg.Endpoint || existing.Bucket != cfg.Bucket || existing.Prefix != cfg.Prefix {
		p.saveCloudState(r2LocalState{
			RemoteCursors:   make(map[string]string),
			RemoteSnapshots: make(map[string]int64),
		})
	}

	return cfg, nil
}

// CloudSyncStatus returns the current status of Cloudflare R2 sync.
func (p *Peer) CloudSyncStatus() model.CloudSyncStatus {
	p.cloudMu.Lock()
	defer p.cloudMu.Unlock()
	cfg := p.loadCloudConfig()
	st := p.loadCloudState()
	return model.CloudSyncStatus{
		Enabled:         cfg.Enabled,
		Configured:      isCloudConfigured(cfg),
		Encrypted:       cfg.EncryptionKey != "",
		Syncing:         p.cloudSyncing.Load(),
		LastSyncAt:      st.LastSyncAt,
		LastMode:        st.LastMode,
		LastError:       st.LastError,
		NotesMerged:     st.LastNotesMerged,
		BlobsDownloaded: st.LastBlobsDown,
		BlobsUploaded:   st.LastBlobsUp,
	}
}

// TestCloudSync verifies credentials, bucket list access, and write/read/delete permission on R2.
func (p *Peer) TestCloudSync(ctx context.Context, cfg model.CloudSyncConfig) error {
	existing := p.GetCloudSyncConfig()
	if strings.TrimSpace(cfg.SecretAccessKey) == "" && cfg.HasSecretAccessKey {
		cfg.SecretAccessKey = existing.SecretAccessKey
	}
	cfg = normalizeCloudSyncConfig(cfg)
	cli, err := newS3Client(cfg.Endpoint, cfg.Bucket, cfg.Region, cfg.AccessKeyID, cfg.SecretAccessKey, activeCloudProxyURL(cfg))
	if err != nil {
		return err
	}
	if _, err := cli.ListObjects(ctx, cfg.Prefix+"/", ""); err != nil {
		return fmt.Errorf("列举桶对象失败: %w", err)
	}
	probeKey := fmt.Sprintf("%s/.whim_probe_%s", cfg.Prefix, randomHex6())
	probeData := []byte("whim-r2-probe")
	if err := cli.PutObject(ctx, probeKey, probeData, "text/plain"); err != nil {
		return fmt.Errorf("写入测试对象失败: %w", err)
	}
	got, found, err := cli.GetObject(ctx, probeKey)
	if err != nil || !found || string(got) != string(probeData) {
		_ = cli.DeleteObject(ctx, probeKey)
		if err != nil {
			return fmt.Errorf("读取测试对象失败: %w", err)
		}
		return errors.New("读取测试对象校验失败")
	}
	_ = cli.DeleteObject(ctx, probeKey)
	return nil
}

// hasOnlineLANPeer returns true when at least one paired LAN peer is currently online via SSE or recent pong.
func (p *Peer) hasOnlineLANPeer() bool {
	now := time.Now().UnixMilli()
	ttlMs := peerLivenessTTL.Milliseconds()
	p.sseMu.Lock()
	defer p.sseMu.Unlock()
	if len(p.activeSSEPeers) > 0 {
		return true
	}
	for _, rec := range p.peerLiveness {
		if rec.Status == "connected" && rec.LastPongAt > 0 && (now-rec.LastPongAt) <= ttlMs {
			return true
		}
	}
	return false
}

// scheduleCloudFallback marks local writes dirty and triggers a 2.5s debounced R2 sync when no LAN peer is online.
func (p *Peer) scheduleCloudFallback() {
	now := time.Now().UnixMilli()
	p.cloudMu.Lock()
	cfg := p.loadCloudConfig()
	st := p.loadCloudState()
	st.LocalDirtyAt = now
	p.saveCloudState(st)
	enabled := cfg.Enabled && cfg.AutoFallback && isCloudConfigured(cfg)
	p.cloudMu.Unlock()

	if !enabled || p.hasOnlineLANPeer() {
		return
	}

	p.cloudTimerMu.Lock()
	if p.cloudDebounceTimer != nil {
		p.cloudDebounceTimer.Stop()
	}
	p.cloudDebounceTimer = time.AfterFunc(2500*time.Millisecond, func() {
		if p.hasOnlineLANPeer() {
			return
		}
		ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		defer cancel()
		if _, err := p.SyncCloudNow(ctx); err != nil {
			log.Printf("[whim-r2] debounced fallback sync failed: %v", err)
		}
	})
	p.cloudTimerMu.Unlock()
}

// FlushBeforeSleep pushes any unpushed local changes to R2 right before macOS sleeps or Android backgrounds.
func (p *Peer) FlushBeforeSleep(ctx context.Context) error {
	p.cloudMu.Lock()
	cfg := p.loadCloudConfig()
	st := p.loadCloudState()
	p.cloudMu.Unlock()

	if !cfg.Enabled || !isCloudConfigured(cfg) {
		return nil
	}
	if st.LocalDirtyAt <= st.LastPushAt && st.LastPushAt > 0 {
		return nil
	}
	_, err := p.syncCloudInternal(ctx, "pre_sleep")
	return err
}

// SyncCloudNow runs an immediate bidirectional incremental sync with Cloudflare R2.
func (p *Peer) SyncCloudNow(ctx context.Context) (model.SyncSummary, error) {
	return p.syncCloudInternal(ctx, "cloud")
}

func (p *Peer) syncCloudInternal(ctx context.Context, mode string) (model.SyncSummary, error) {
	var summary model.SyncSummary

	if !p.cloudSyncing.CompareAndSwap(false, true) {
		return summary, nil
	}
	defer p.cloudSyncing.Store(false)

	p.cloudMu.Lock()
	cfg := p.loadCloudConfig()
	st := p.loadCloudState()
	p.cloudMu.Unlock()

	if !cfg.Enabled || !isCloudConfigured(cfg) {
		return summary, errors.New("云端同步未启用或配置不完整")
	}

	cli, err := newS3Client(cfg.Endpoint, cfg.Bucket, cfg.Region, cfg.AccessKeyID, cfg.SecretAccessKey, activeCloudProxyURL(cfg))
	if err != nil {
		p.recordCloudError(err)
		return summary, err
	}

	var encKey []byte
	if cfg.EncryptionKey != "" {
		encKey = deriveCloudAESKey(cfg.EncryptionKey)
	}

	prefix := cfg.Prefix
	devicesPrefix := prefix + "/devices/"

	// 1. Pull remote devices' snapshots & incremental deltas
	allDeviceKeys, err := cli.ListObjects(ctx, devicesPrefix, "")
	if err != nil {
		p.recordCloudError(err)
		return summary, fmt.Errorf("列举云端设备日志失败: %w", err)
	}

	type remoteDeviceFiles struct {
		snapshotKey string
		deltaKeys   []string
	}
	remoteDevices := make(map[string]*remoteDeviceFiles)
	for _, k := range allDeviceKeys {
		rest := strings.TrimPrefix(k, devicesPrefix)
		slashIdx := strings.IndexByte(rest, '/')
		if slashIdx <= 0 {
			continue
		}
		devID := rest[:slashIdx]
		if devID == p.peerID {
			continue
		}
		sub := rest[slashIdx+1:]
		df, ok := remoteDevices[devID]
		if !ok {
			df = &remoteDeviceFiles{}
			remoteDevices[devID] = df
		}
		if strings.HasPrefix(sub, "snapshot.") {
			df.snapshotKey = k
		} else if strings.HasPrefix(sub, "deltas/") {
			df.deltaKeys = append(df.deltaKeys, k)
		}
	}

	totalMerged := 0
	for devID, df := range remoteDevices {
		sort.Strings(df.deltaKeys)
		cursor := st.RemoteCursors[devID]

		// First time seeing this remote device (or no cursor yet): load snapshot if available
		if cursor == "" && df.snapshotKey != "" {
			if raw, found, gerr := cli.GetObject(ctx, df.snapshotKey); gerr == nil && found {
				payload, derr := decodeCloudPayload(raw, encKey)
				if derr != nil {
					p.recordCloudError(derr)
					return summary, derr
				}
				if len(payload.Notes) > 0 || len(payload.Attachments) > 0 {
					m, merr := p.store.MergeRemote(payload.Notes, payload.Attachments)
					if merr != nil {
						p.recordCloudError(merr)
						return summary, merr
					}
					totalMerged += m
				}
				st.RemoteSnapshots[devID] = payload.CreatedAt
			}
		}

		for _, dk := range df.deltaKeys {
			if cursor != "" && dk <= cursor {
				continue
			}
			raw, found, gerr := cli.GetObject(ctx, dk)
			if gerr != nil {
				p.recordCloudError(gerr)
				return summary, fmt.Errorf("拉取云端增量失败: %w", gerr)
			}
			if !found {
				continue
			}
			payload, derr := decodeCloudPayload(raw, encKey)
			if derr != nil {
				p.recordCloudError(derr)
				return summary, derr
			}
			if len(payload.Notes) > 0 || len(payload.Attachments) > 0 {
				m, merr := p.store.MergeRemote(payload.Notes, payload.Attachments)
				if merr != nil {
					p.recordCloudError(merr)
					return summary, merr
				}
				totalMerged += m
			}
			cursor = dk
		}
		if cursor != "" {
			st.RemoteCursors[devID] = cursor
		}
	}

	// 2. Download any missing image blobs referenced by newly merged notes
	missingBlobs, _ := p.store.MissingBlobs()
	blobsDown := 0
	if len(missingBlobs) > 0 {
		var downCount atomic.Int64
		jobs := make(chan string, len(missingBlobs))
		for _, h := range missingBlobs {
			jobs <- h
		}
		close(jobs)
		workers := 4
		if len(missingBlobs) < workers {
			workers = len(missingBlobs)
		}
		var wg sync.WaitGroup
		for i := 0; i < workers; i++ {
			wg.Add(1)
			go func() {
				defer wg.Done()
				for hash := range jobs {
					if ctx.Err() != nil {
						return
					}
					blobKey := fmt.Sprintf("%s/blobs/%s", prefix, hash)
					raw, found, gerr := cli.GetObject(ctx, blobKey)
					if gerr != nil || !found || len(raw) == 0 {
						continue
					}
					plain, mime, derr := decodeCloudBlob(raw, encKey)
					if derr != nil || len(plain) == 0 {
						continue
					}
					sum := sha256.Sum256(plain)
					if hex.EncodeToString(sum[:]) != hash {
						continue
					}
					if _, _, _, serr := p.store.SaveBlob(plain, mime); serr == nil {
						downCount.Add(1)
					}
				}
			}()
		}
		wg.Wait()
		blobsDown = int(downCount.Load())
	}

	// 3. Push local incremental changes since LastPushAt
	nowMs := time.Now().UnixMilli()
	var sinceMs int64
	if st.LastPushAt > clockMarginMs {
		sinceMs = st.LastPushAt - clockMarginMs
	}
	localNotes, localAtts, err := p.store.ListChangesSince(sinceMs)
	if err != nil {
		p.recordCloudError(err)
		return summary, err
	}

	// Upload referenced blobs before publishing the delta so remote devices can fetch them immediately
	blobsUp := 0
	if len(localAtts) > 0 {
		uniqueHashes := make(map[string]struct{}, len(localAtts))
		for _, att := range localAtts {
			if !att.Deleted && len(att.SHA256) == 64 {
				uniqueHashes[att.SHA256] = struct{}{}
			}
		}
		if len(uniqueHashes) > 0 {
			var upCount atomic.Int64
			jobs := make(chan string, len(uniqueHashes))
			for h := range uniqueHashes {
				jobs <- h
			}
			close(jobs)
			workers := 4
			if len(uniqueHashes) < workers {
				workers = len(uniqueHashes)
			}
			var wg sync.WaitGroup
			for i := 0; i < workers; i++ {
				wg.Add(1)
				go func() {
					defer wg.Done()
					for hash := range jobs {
						if ctx.Err() != nil {
							return
						}
						blobKey := fmt.Sprintf("%s/blobs/%s", prefix, hash)
						exists, herr := cli.HeadObject(ctx, blobKey)
						if herr == nil && exists {
							continue
						}
						data, mime, rerr := p.store.ReadBlob(hash)
						if rerr != nil || len(data) == 0 {
							continue
						}
						encoded, eerr := encodeCloudBlob(data, mime, encKey)
						if eerr != nil {
							continue
						}
						if perr := cli.PutObject(ctx, blobKey, encoded, "application/octet-stream"); perr == nil {
							upCount.Add(1)
						}
					}
				}()
			}
			wg.Wait()
			blobsUp = int(upCount.Load())
		}
	}

	if len(localNotes) > 0 || len(localAtts) > 0 {
		// Strip machine-local paths before uploading
		cleanAtts := make([]model.Attachment, len(localAtts))
		copy(cleanAtts, localAtts)
		for i := range cleanAtts {
			cleanAtts[i].LocalPath = ""
		}
		cleanNotes := make([]model.Note, len(localNotes))
		copy(cleanNotes, localNotes)
		for i := range cleanNotes {
			if len(cleanNotes[i].Attachments) > 0 {
				attsCopy := make([]model.Attachment, len(cleanNotes[i].Attachments))
				copy(attsCopy, cleanNotes[i].Attachments)
				for j := range attsCopy {
					attsCopy[j].LocalPath = ""
				}
				cleanNotes[i].Attachments = attsCopy
			}
		}

		payload := r2DeltaPayload{
			Version:     1,
			PeerID:      p.peerID,
			DisplayName: p.displayName,
			CreatedAt:   nowMs,
			Notes:       cleanNotes,
			Attachments: cleanAtts,
		}
		encoded, ext, eerr := encodeCloudPayload(payload, encKey)
		if eerr != nil {
			p.recordCloudError(eerr)
			return summary, eerr
		}
		deltaKey := fmt.Sprintf("%s/devices/%s/deltas/%013d-%s.%s", prefix, p.peerID, nowMs, randomHex6(), ext)
		if perr := cli.PutObject(ctx, deltaKey, encoded, "application/octet-stream"); perr != nil {
			p.recordCloudError(perr)
			return summary, fmt.Errorf("上传云端增量失败: %w", perr)
		}
		st.LastPushAt = nowMs
		st.DeltasSinceCompact++

		// Compact own deltas into a single snapshot every 50 deltas to keep R2 clean and fast
		if st.DeltasSinceCompact >= cloudCompactEvery {
			if cerr := p.compactOwnCloudDeltas(ctx, cli, prefix, encKey); cerr == nil {
				st.DeltasSinceCompact = 0
			}
		}
	}

	st.LastSyncAt = nowMs
	st.LastMode = mode
	st.LastError = ""
	st.LastNotesMerged = totalMerged
	st.LastBlobsDown = blobsDown
	st.LastBlobsUp = blobsUp

	p.cloudMu.Lock()
	p.saveCloudState(st)
	p.cloudMu.Unlock()

	if totalMerged > 0 || blobsDown > 0 {
		p.NotifyChanged()
	}

	summary.NotesMerged = totalMerged
	summary.BlobsDownloaded = blobsDown
	summary.BlobsUploaded = blobsUp
	return summary, nil
}

func (p *Peer) compactOwnCloudDeltas(ctx context.Context, cli *s3Client, prefix string, encKey []byte) error {
	allNotes, allAtts, err := p.store.ListChangesSince(0)
	if err != nil {
		return err
	}
	for i := range allAtts {
		allAtts[i].LocalPath = ""
	}
	for i := range allNotes {
		for j := range allNotes[i].Attachments {
			allNotes[i].Attachments[j].LocalPath = ""
		}
	}
	snap := r2DeltaPayload{
		Version:     1,
		PeerID:      p.peerID,
		DisplayName: p.displayName,
		CreatedAt:   time.Now().UnixMilli(),
		IsSnapshot:  true,
		Notes:       allNotes,
		Attachments: allAtts,
	}
	encoded, ext, err := encodeCloudPayload(snap, encKey)
	if err != nil {
		return err
	}
	snapKey := fmt.Sprintf("%s/devices/%s/snapshot.%s", prefix, p.peerID, ext)
	if err := cli.PutObject(ctx, snapKey, encoded, "application/octet-stream"); err != nil {
		return err
	}
	deltaPrefix := fmt.Sprintf("%s/devices/%s/deltas/", prefix, p.peerID)
	oldKeys, err := cli.ListObjects(ctx, deltaPrefix, "")
	if err != nil {
		return nil
	}
	sort.Strings(oldKeys)
	// Keep the newest 2 deltas as a safety buffer for concurrent readers, prune the rest
	if len(oldKeys) > 2 {
		for _, k := range oldKeys[:len(oldKeys)-2] {
			_ = cli.DeleteObject(ctx, k)
		}
	}
	return nil
}

func (p *Peer) recordCloudError(err error) {
	if err == nil {
		return
	}
	p.cloudMu.Lock()
	st := p.loadCloudState()
	st.LastError = err.Error()
	p.saveCloudState(st)
	p.cloudMu.Unlock()
}

func deriveCloudAESKey(passphrase string) []byte {
	h := sha256.Sum256([]byte("whim-r2-e2e-v1:" + passphrase))
	for i := 0; i < 10000; i++ {
		h = sha256.Sum256(h[:])
	}
	return h[:]
}

func encodeCloudPayload(payload r2DeltaPayload, encKey []byte) ([]byte, string, error) {
	raw, err := json.Marshal(payload)
	if err != nil {
		return nil, "", err
	}
	var gzBuf bytes.Buffer
	gw := gzip.NewWriter(&gzBuf)
	if _, err := gw.Write(raw); err != nil {
		return nil, "", err
	}
	if err := gw.Close(); err != nil {
		return nil, "", err
	}
	compressed := gzBuf.Bytes()
	if len(encKey) == 0 {
		return compressed, "json.gz", nil
	}
	enc, err := encryptAESGCM(compressed, encKey)
	if err != nil {
		return nil, "", err
	}
	return enc, "enc", nil
}

func decodeCloudPayload(data []byte, encKey []byte) (r2DeltaPayload, error) {
	var payload r2DeltaPayload
	body := data
	if len(body) >= 4 && string(body[:4]) == cloudMagicHeader {
		if len(encKey) == 0 {
			return payload, errors.New("云端数据已端到端加密，请在设置中填写相同的加密口令")
		}
		plain, err := decryptAESGCM(body, encKey)
		if err != nil {
			return payload, errors.New("云端数据解密失败，请检查端到端加密口令是否一致")
		}
		body = plain
	}
	gr, err := gzip.NewReader(bytes.NewReader(body))
	if err != nil {
		return payload, fmt.Errorf("解压云端增量失败: %w", err)
	}
	defer gr.Close()
	raw, err := io.ReadAll(io.LimitReader(gr, 32<<20))
	if err != nil {
		return payload, fmt.Errorf("读取云端增量失败: %w", err)
	}
	if err := json.Unmarshal(raw, &payload); err != nil {
		return payload, fmt.Errorf("解析云端增量 JSON 失败: %w", err)
	}
	return payload, nil
}

func encodeCloudBlob(data []byte, mime string, encKey []byte) ([]byte, error) {
	if mime == "" {
		mime = "image/png"
	}
	env := r2BlobEnvelope{MIME: mime, Data: data}
	raw, err := json.Marshal(env)
	if err != nil {
		return nil, err
	}
	if len(encKey) == 0 {
		return raw, nil
	}
	return encryptAESGCM(raw, encKey)
}

func decodeCloudBlob(raw []byte, encKey []byte) ([]byte, string, error) {
	body := raw
	if len(body) >= 4 && string(body[:4]) == cloudMagicHeader {
		if len(encKey) == 0 {
			return nil, "", errors.New("云端图片已加密，缺少加密口令")
		}
		plain, err := decryptAESGCM(body, encKey)
		if err != nil {
			return nil, "", errors.New("云端图片解密失败")
		}
		body = plain
	}
	var env r2BlobEnvelope
	if err := json.Unmarshal(body, &env); err == nil && len(env.Data) > 0 {
		mime := env.MIME
		if mime == "" {
			mime = "image/png"
		}
		return env.Data, mime, nil
	}
	return body, "image/png", nil
}

func encryptAESGCM(plaintext, key []byte) ([]byte, error) {
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	gcm, err := cipher.NewGCM(block)
	if err != nil {
		return nil, err
	}
	nonce := make([]byte, gcm.NonceSize())
	if _, err := rand.Read(nonce); err != nil {
		return nil, err
	}
	sealed := gcm.Seal(nil, nonce, plaintext, nil)
	out := make([]byte, 0, len(cloudMagicHeader)+len(nonce)+len(sealed))
	out = append(out, []byte(cloudMagicHeader)...)
	out = append(out, nonce...)
	out = append(out, sealed...)
	return out, nil
}

func decryptAESGCM(ciphertext, key []byte) ([]byte, error) {
	if len(ciphertext) < len(cloudMagicHeader)+12 {
		return nil, errors.New("ciphertext too short")
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	gcm, err := cipher.NewGCM(block)
	if err != nil {
		return nil, err
	}
	nonceSize := gcm.NonceSize()
	if len(ciphertext) < len(cloudMagicHeader)+nonceSize {
		return nil, errors.New("ciphertext too short")
	}
	nonce := ciphertext[len(cloudMagicHeader) : len(cloudMagicHeader)+nonceSize]
	ct := ciphertext[len(cloudMagicHeader)+nonceSize:]
	return gcm.Open(nil, nonce, ct, nil)
}

func randomHex6() string {
	var b [3]byte
	_, _ = rand.Read(b[:])
	return hex.EncodeToString(b[:])
}
