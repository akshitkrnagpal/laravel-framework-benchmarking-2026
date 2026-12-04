/*
|--------------------------------------------------------------------------
| Routes file
|--------------------------------------------------------------------------
|
| The routes file is used for defining the HTTP routes.
|
*/

import router from '@adonisjs/core/services/router'

router.get('/', () => {
  return { hello: 'world' }
})

router.get('/up', ({ response }) => response.ok(''))

const ChirpsController = () => import('#controllers/chirps_controller')

router
  .group(() => {
    router.get('chirps', [ChirpsController, 'index'])
    router.get('chirps/:id', [ChirpsController, 'show'])
  })
  .prefix('/api/v1')
