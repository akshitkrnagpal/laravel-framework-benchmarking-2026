package models

import "time"

type Chirp struct {
	ID        int64      `json:"id"`
	Text      string     `json:"text"`
	AuthorID  int64      `json:"author_id"`
	CreatedAt *time.Time `json:"created_at"`
	UpdatedAt *time.Time `json:"updated_at"`

	Author *Author `json:"author,omitzero" model:"belongs_to"`
}
