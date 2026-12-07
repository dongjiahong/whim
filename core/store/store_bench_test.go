package store

import (
	"fmt"
	"testing"

	"whim/core/model"
)

func seedBenchStore(b *testing.B, count int) *Store {
	b.Helper()
	s, err := Open(b.TempDir())
	if err != nil {
		b.Fatalf("open store: %v", err)
	}
	b.Cleanup(func() { _ = s.Close() })

	tx, err := s.db.Begin()
	if err != nil {
		b.Fatalf("begin tx: %v", err)
	}
	tagsPool := []string{
		"#工作/架构/同步",
		"#交易/价格行为/双腿回调",
		"#读书/方法论",
		"#灵感/产品",
		"#项目/whim/性能",
	}
	for i := 0; i < count; i++ {
		ts := int64(1700000000000) + int64(i)*60_000
		id := model.NewULIDAt(ts)
		tag := tagsPool[i%len(tagsPool)]
		content := fmt.Sprintf("%s 第 %d 条闪念笔记：记录关于本地优先架构、局域网同步与流畅交互的思考关键词 Alpha%d。", tag, i, i%97)
		n := &model.Note{
			ID:        id,
			Content:   content,
			Pinned:    i == count-1,
			CreatedAt: ts,
			UpdatedAt: ts,
			Stamps: model.FieldStamps{
				Content:     ts,
				Pinned:      ts,
				Archived:    ts,
				Deleted:     ts,
				Attachments: ts,
			},
		}
		if err := s.upsertNoteTx(tx, n); err != nil {
			_ = tx.Rollback()
			b.Fatalf("seed note %d: %v", i, err)
		}
	}
	if err := tx.Commit(); err != nil {
		b.Fatalf("commit seed: %v", err)
	}
	return s
}

func BenchmarkListNotesPage_1000(b *testing.B) {
	s := seedBenchStore(b, 1000)
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		page, err := s.ListNotesPage(model.ListFilter{Limit: 50})
		if err != nil || len(page.Notes) != 50 {
			b.Fatalf("unexpected page: err=%v len=%d", err, len(page.Notes))
		}
	}
}

func BenchmarkFTS5Search_1000(b *testing.B) {
	s := seedBenchStore(b, 1000)
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		page, err := s.ListNotesPage(model.ListFilter{Query: "双腿回调", Limit: 50})
		if err != nil || len(page.Notes) == 0 {
			b.Fatalf("unexpected search: err=%v len=%d", err, len(page.Notes))
		}
	}
}

func BenchmarkGetStats_1000(b *testing.B) {
	s := seedBenchStore(b, 1000)
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if _, err := s.GetStats(90); err != nil {
			b.Fatalf("get stats: %v", err)
		}
	}
}

func BenchmarkListTagTree_1000(b *testing.B) {
	s := seedBenchStore(b, 1000)
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if _, err := s.ListTagTree(); err != nil {
			b.Fatalf("list tag tree: %v", err)
		}
	}
}

func BenchmarkCreateNote(b *testing.B) {
	s, err := Open(b.TempDir())
	if err != nil {
		b.Fatalf("open store: %v", err)
	}
	defer s.Close()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if _, err := s.CreateNote(fmt.Sprintf("#灵感/测试 基准写入笔记 #%d", i), nil); err != nil {
			b.Fatalf("create note: %v", err)
		}
	}
}
