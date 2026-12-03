package migrations

import (
	"context"
	"fmt"
	"time"

	"go.laravel.com/db"
)

func seedChirperData(ctx context.Context) error {
	ts := time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)
	return db.Transaction(ctx, func(ctx context.Context) error {
		var authors, chirps []db.Values
		for id := 1; id <= 10; id++ {
			authors = append(authors, db.Values{
				"id": id, "username": fmt.Sprintf("author%d", id),
				"created_at": ts, "updated_at": ts,
			})
		}
		if err := db.Table("authors").Insert(ctx, authors...); err != nil {
			return err
		}
		for id := 1; id <= 200; id++ {
			chirps = append(chirps, db.Values{
				"id": id, "text": fmt.Sprintf("Chirp %d", id), "author_id": (id-1)%10 + 1,
				"created_at": ts, "updated_at": ts,
			})
		}
		return db.Table("chirps").Insert(ctx, chirps...)
	})
}
