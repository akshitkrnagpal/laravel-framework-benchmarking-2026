package migrations

import (
	"context"
	"fmt"

	"go.laravel.com/db"
	"go.laravel.com/schema"
)

// Same schema and seed as the repo's other apps. MySQL commits DDL implicitly,
// so each table gets its own migration.
var All = []db.Migration{
	{Name: "2026_11_17_000000_create_authors_table", Run: createAuthorsTable},
	{Name: "2026_11_17_000001_create_chirps_table", Run: createChirpsTable},
	{Name: "2026_11_17_000002_seed_chirper_data", Run: seedChirperData},
}

func createAuthorsTable(ctx context.Context) error {
	return schema.Create(ctx, "authors", func(table *schema.Blueprint) {
		table.ID()
		table.String("username")
		table.Timestamps()
	})
}

func createChirpsTable(ctx context.Context) error {
	return schema.Create(ctx, "chirps", func(table *schema.Blueprint) {
		table.ID()
		table.String("text")
		table.ForeignID("author_id").Constrained()
		table.Timestamps()
	})
}

func seedChirperData(ctx context.Context) error {
	const timestamp = "2026-01-01 00:00:00"

	for id := 1; id <= 10; id++ {
		if err := db.Table("authors").Insert(ctx, db.Values{
			"id": id, "username": fmt.Sprintf("author%d", id),
			"created_at": timestamp, "updated_at": timestamp,
		}); err != nil {
			return err
		}
	}

	for id := 1; id <= 200; id++ {
		if err := db.Table("chirps").Insert(ctx, db.Values{
			"id": id, "text": fmt.Sprintf("Chirp %d", id), "author_id": (id-1)%10 + 1,
			"created_at": timestamp, "updated_at": timestamp,
		}); err != nil {
			return err
		}
	}

	return nil
}
