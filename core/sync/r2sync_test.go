package sync

import (
	"context"
	"encoding/xml"
	"io"
	"net/http"
	"net/http/httptest"
	"sort"
	"strings"
	"sync"
	"testing"
	"time"

	"whim/core/model"
	"whim/core/store"
)

type mockS3Server struct {
	mu      sync.Mutex
	objects map[string][]byte
	srv     *httptest.Server
}

func newMockS3Server(t *testing.T) *mockS3Server {
	t.Helper()
	m := &mockS3Server{objects: make(map[string][]byte)}
	m.srv = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		path := strings.TrimPrefix(r.URL.Path, "/")
		parts := strings.SplitN(path, "/", 2)
		key := ""
		if len(parts) == 2 {
			key = parts[1]
		}

		m.mu.Lock()
		defer m.mu.Unlock()

		switch r.Method {
		case http.MethodGet:
			if r.URL.Query().Get("list-type") == "2" {
				prefix := r.URL.Query().Get("prefix")
				var keys []string
				for k := range m.objects {
					if strings.HasPrefix(k, prefix) {
						keys = append(keys, k)
					}
				}
				sort.Strings(keys)
				type item struct {
					Key string `xml:"Key"`
				}
				type res struct {
					XMLName  xml.Name `xml:"ListBucketResult"`
					Contents []item   `xml:"Contents"`
				}
				var out res
				for _, k := range keys {
					out.Contents = append(out.Contents, item{Key: k})
				}
				w.Header().Set("Content-Type", "application/xml")
				_ = xml.NewEncoder(w).Encode(out)
				return
			}
			data, ok := m.objects[key]
			if !ok {
				http.NotFound(w, r)
				return
			}
			_, _ = w.Write(data)
		case http.MethodHead:
			if _, ok := m.objects[key]; !ok {
				http.NotFound(w, r)
				return
			}
			w.WriteHeader(http.StatusOK)
		case http.MethodPut:
			body, _ := io.ReadAll(r.Body)
			m.objects[key] = body
			w.WriteHeader(http.StatusOK)
		case http.MethodDelete:
			delete(m.objects, key)
			w.WriteHeader(http.StatusNoContent)
		default:
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		}
	}))
	t.Cleanup(m.srv.Close)
	return m
}

func TestR2CloudSyncBidirectionalWithBlobsAndE2E(t *testing.T) {
	s3 := newMockS3Server(t)

	stA, err := store.Open(t.TempDir())
	if err != nil {
		t.Fatalf("open store A: %v", err)
	}
	defer stA.Close()
	peerA := NewPeer(stA, "peer_mac", "MacBook", "111111")

	stB, err := store.Open(t.TempDir())
	if err != nil {
		t.Fatalf("open store B: %v", err)
	}
	defer stB.Close()
	peerB := NewPeer(stB, "peer_android", "Pixel", "222222")

	cfg := model.CloudSyncConfig{
		Enabled:         true,
		Endpoint:        s3.srv.URL,
		Bucket:          "whim-bucket",
		Region:          "auto",
		Prefix:          "whim",
		AccessKeyID:     "ak-test",
		SecretAccessKey: "sk-test",
		EncryptionKey:   "my-secret-passphrase",
		AutoFallback:    true,
	}
	if _, err := peerA.SaveCloudSyncConfig(cfg); err != nil {
		t.Fatalf("save cfg A: %v", err)
	}
	if _, err := peerB.SaveCloudSyncConfig(cfg); err != nil {
		t.Fatalf("save cfg B: %v", err)
	}

	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()

	// Test connection probe
	if err := peerA.TestCloudSync(ctx, cfg); err != nil {
		t.Fatalf("TestCloudSync failed: %v", err)
	}

	// Device A creates a note with an image blob
	imgBytes := []byte("fake-png-image-payload-for-whim-r2-test")
	hash, _, size, err := stA.SaveBlob(imgBytes, "image/png")
	if err != nil {
		t.Fatalf("save blob A: %v", err)
	}
	noteA, err := stA.CreateNote("来自 Mac 的想法 #灵感", []model.Attachment{{
		SHA256:    hash,
		MIME:      "image/png",
		SizeBytes: size,
	}})
	if err != nil {
		t.Fatalf("create note A: %v", err)
	}

	// Device A syncs to R2
	sumA, err := peerA.SyncCloudNow(ctx)
	if err != nil {
		t.Fatalf("peerA SyncCloudNow: %v", err)
	}
	if sumA.BlobsUploaded != 1 {
		t.Fatalf("expected 1 blob uploaded, got %d", sumA.BlobsUploaded)
	}

	// Device B creates its own note and syncs with R2 (should pull A's note + blob and push B's note)
	noteB, err := stB.CreateNote("来自手机的笔记 #随手记", nil)
	if err != nil {
		t.Fatalf("create note B: %v", err)
	}
	sumB, err := peerB.SyncCloudNow(ctx)
	if err != nil {
		t.Fatalf("peerB SyncCloudNow: %v", err)
	}
	if sumB.NotesMerged < 1 || sumB.BlobsDownloaded != 1 {
		t.Fatalf("expected >=1 note merged & 1 blob downloaded on B, got %+v", sumB)
	}

	// Verify blob on B matches original bytes
	gotBytes, gotMime, err := stB.ReadBlob(hash)
	if err != nil || string(gotBytes) != string(imgBytes) || gotMime != "image/png" {
		t.Fatalf("blob mismatch on B: err=%v mime=%q len=%d", err, gotMime, len(gotBytes))
	}

	// Device A syncs again and pulls B's note
	sumA2, err := peerA.SyncCloudNow(ctx)
	if err != nil {
		t.Fatalf("peerA second SyncCloudNow: %v", err)
	}
	if sumA2.NotesMerged < 1 {
		t.Fatalf("expected A to merge B's note, got %+v", sumA2)
	}

	notesA, err := stA.ListNotes(model.ListFilter{Limit: 20})
	if err != nil || len(notesA) != 2 {
		t.Fatalf("expected 2 notes on A, got %d (err=%v)", len(notesA), err)
	}
	notesB, err := stB.ListNotes(model.ListFilter{Limit: 20})
	if err != nil || len(notesB) != 2 {
		t.Fatalf("expected 2 notes on B, got %d (err=%v)", len(notesB), err)
	}
	_ = noteA
	_ = noteB

	// Wrong encryption passphrase on Device C should fail cleanly
	stC, err := store.Open(t.TempDir())
	if err != nil {
		t.Fatalf("open store C: %v", err)
	}
	defer stC.Close()
	peerC := NewPeer(stC, "peer_c", "WrongKey", "333333")
	wrongCfg := cfg
	wrongCfg.EncryptionKey = "wrong-passphrase"
	if _, err := peerC.SaveCloudSyncConfig(wrongCfg); err != nil {
		t.Fatalf("save cfg C: %v", err)
	}
	if _, err := peerC.SyncCloudNow(ctx); err == nil {
		t.Fatalf("expected decryption error with wrong passphrase, got nil")
	}
}

func TestR2CloudSyncWithProxy(t *testing.T) {
	s3 := newMockS3Server(t)

	var proxyHits int
	var mu sync.Mutex
	proxySrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		proxyHits++
		mu.Unlock()
		outReq, err := http.NewRequestWithContext(r.Context(), r.Method, r.RequestURI, r.Body)
		if err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		outReq.Header = r.Header.Clone()
		resp, err := http.DefaultTransport.RoundTrip(outReq)
		if err != nil {
			http.Error(w, err.Error(), http.StatusBadGateway)
			return
		}
		defer resp.Body.Close()
		for k, vals := range resp.Header {
			for _, v := range vals {
				w.Header().Add(k, v)
			}
		}
		w.WriteHeader(resp.StatusCode)
		_, _ = io.Copy(w, resp.Body)
	}))
	defer proxySrv.Close()

	st, err := store.Open(t.TempDir())
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	defer st.Close()
	peer := NewPeer(st, "peer_proxy", "MacBook", "111111")

	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()

	cfg := model.CloudSyncConfig{
		Enabled:         true,
		Endpoint:        s3.srv.URL,
		Bucket:          "whim-bucket",
		Region:          "auto",
		Prefix:          "whim",
		AccessKeyID:     "ak-test",
		SecretAccessKey: "sk-test",
		ProxyEnabled:    true,
		ProxyURL:        strings.TrimPrefix(proxySrv.URL, "http://"),
	}
	if err := peer.TestCloudSync(ctx, cfg); err != nil {
		t.Fatalf("TestCloudSync via proxy failed: %v", err)
	}
	mu.Lock()
	hits := proxyHits
	mu.Unlock()
	if hits < 4 {
		t.Fatalf("expected proxy to handle list/put/get/delete (>=4 hits), got %d", hits)
	}

	// Default proxy URL should be populated when empty.
	saved, err := peer.SaveCloudSyncConfig(model.CloudSyncConfig{
		Enabled: false,
	})
	if err != nil {
		t.Fatalf("save default cfg: %v", err)
	}
	if saved.ProxyURL != defaultCloudProxyURL {
		t.Fatalf("expected default proxy %q, got %q", defaultCloudProxyURL, saved.ProxyURL)
	}

	// Unsupported scheme should be rejected on save.
	badCfg := cfg
	badCfg.ProxyURL = "ftp" + "://127.0.0.1:7890"
	if _, err := peer.SaveCloudSyncConfig(badCfg); err == nil {
		t.Fatalf("expected error for unsupported proxy scheme")
	}
}
