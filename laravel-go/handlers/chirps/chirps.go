package chirps

import (
	"go.laravel.com/model"
	"go.laravel.com/web"

	"chirper/models"
)

func Index(r *web.Request) *web.Response {
	page, err := model.Query[models.Chirp]().With("author").Latest("id").Paginate(r, r.Page(50))
	if err != nil {
		return web.Fail(err)
	}
	return web.JSON(page)
}

func Show(r *web.Request) *web.Response {
	chirp, err := model.Query[models.Chirp]().With("author").FromRoute(r, "chirp")
	if err != nil {
		return web.Fail(err)
	}
	return web.JSON(chirp)
}
