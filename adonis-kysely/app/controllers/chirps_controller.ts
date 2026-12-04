import type { HttpContext } from '@adonisjs/core/http'
import { db } from '#services/db'

const PER_PAGE = 50

// MySQL "2026-01-01 00:00:00" (UTC) -> "2026-01-01T00:00:00Z", the format Laravel Rust and Go emit.
const iso = (value: string | null) => (value === null ? null : `${value.replace(' ', 'T')}Z`)
const row = <T extends { created_at: string | null; updated_at: string | null }>(r: T) => ({
  ...r,
  created_at: iso(r.created_at),
  updated_at: iso(r.updated_at),
})

/**
 * Same queries as Laravel's `Chirp::with('author')->orderByDesc('id')->paginate(50)`:
 * a count, the page of chirps, then their authors with `where id in (...)`.
 * The JSON keeps Laravel's paginator envelope so the k6 script validates it unchanged.
 */
export default class ChirpsController {
  async index({ request }: HttpContext) {
    const requested = Number.parseInt(String(request.input('page', '1')), 10)
    const page = Number.isSafeInteger(requested) && requested > 0 ? requested : 1

    const { total } = await db
      .selectFrom('chirps')
      .select((eb) => eb.fn.countAll<number>().as('total'))
      .executeTakeFirstOrThrow()

    const chirps = await db
      .selectFrom('chirps')
      .selectAll()
      .orderBy('id', 'desc')
      .limit(PER_PAGE)
      .offset((page - 1) * PER_PAGE)
      .execute()

    const authorIds = [...new Set(chirps.map((chirp) => chirp.author_id))]
    const authors = authorIds.length
      ? await db.selectFrom('authors').selectAll().where('id', 'in', authorIds).execute()
      : []
    const authorsById = new Map(authors.map((author) => [author.id, row(author)]))

    const count = Number(total)
    const lastPage = Math.max(1, Math.ceil(count / PER_PAGE))
    const path = `${request.protocol()}://${request.host()}/api/v1/chirps`
    const url = (n: number) => `${path}?page=${n}`
    const from = chirps.length ? (page - 1) * PER_PAGE + 1 : null

    const links = [
      { url: page > 1 ? url(page - 1) : null, label: '&laquo; Previous', page: page > 1 ? page - 1 : null, active: false },
      ...Array.from({ length: lastPage }, (_, i) => ({ url: url(i + 1), label: String(i + 1), page: i + 1, active: i + 1 === page })),
      { url: page < lastPage ? url(page + 1) : null, label: 'Next &raquo;', page: page < lastPage ? page + 1 : null, active: false },
    ]

    return {
      current_page: page,
      data: chirps.map((chirp) => ({ ...row(chirp), author: authorsById.get(chirp.author_id) ?? null })),
      first_page_url: url(1),
      from,
      last_page: lastPage,
      last_page_url: url(lastPage),
      links,
      next_page_url: page < lastPage ? url(page + 1) : null,
      path,
      per_page: PER_PAGE,
      prev_page_url: page > 1 ? url(page - 1) : null,
      to: from === null ? null : from + chirps.length - 1,
      total: count,
    }
  }

  async show({ params, response }: HttpContext) {
    const id = Number.parseInt(String(params.id), 10)
    const chirp = Number.isSafeInteger(id)
      ? await db.selectFrom('chirps').selectAll().where('id', '=', id).limit(1).executeTakeFirst()
      : undefined
    if (!chirp) {
      return response.notFound({ message: 'Not Found' })
    }

    const author = await db
      .selectFrom('authors')
      .selectAll()
      .where('id', 'in', [chirp.author_id])
      .executeTakeFirst()

    return { ...row(chirp), author: author ? row(author) : null }
  }
}
