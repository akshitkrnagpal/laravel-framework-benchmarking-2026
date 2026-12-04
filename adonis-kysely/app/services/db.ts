import { Kysely, MysqlDialect, type Generated } from 'kysely'
import { createPool } from 'mysql2'
import env from '#start/env'

interface AuthorsTable {
  id: Generated<number>
  username: string
  created_at: string | null
  updated_at: string | null
}

interface ChirpsTable {
  id: Generated<number>
  text: string
  author_id: number
  created_at: string | null
  updated_at: string | null
}

export interface Database {
  authors: AuthorsTable
  chirps: ChirpsTable
}

export const db = new Kysely<Database>({
  dialect: new MysqlDialect({
    pool: createPool({
      host: env.get('MYSQL_HOST'),
      port: env.get('MYSQL_PORT'),
      user: env.get('MYSQL_USER'),
      password: env.get('MYSQL_PASSWORD'),
      database: env.get('MYSQL_DATABASE'),
      // Same pool size as the Laravel Rust app (DB_MAX_CONNECTIONS=20).
      connectionLimit: env.get('DB_MAX_CONNECTIONS'),
      // Return DATETIME/TIMESTAMP as strings; the controller formats them like Laravel does.
      dateStrings: true,
    }),
  }),
})
