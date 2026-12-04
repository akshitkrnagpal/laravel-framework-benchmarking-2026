package chirps

import (
	"go.laravel.com/model"
	"go.laravel.com/web"

	"app/models"
)

// Index mirrors Chirp::with('author')->orderByDesc('id')->paginate(50).
func Index(r *web.Request) *web.Response {
	chirps, err := model.Query[models.Chirp]().With("author").OrderByDesc("id").Paginate(r, r.Page(50))
	if err != nil {
		return web.Fail(err)
	}

	return web.JSON(chirps)
}

// Show mirrors route-model binding plus $chirp->load('author').
func Show(r *web.Request) *web.Response {
	chirp, err := model.FromRoute[models.Chirp](r, "chirp")
	if err != nil {
		return web.Fail(err)
	}

	if err := model.Load(r, &chirp, "author"); err != nil {
		return web.Fail(err)
	}

	return web.JSON(chirp)
}
