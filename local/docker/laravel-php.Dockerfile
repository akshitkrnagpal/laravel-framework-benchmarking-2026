# Laravel 13 + Octane on FrankenPHP, PHP 8.5 (Cloud: "Use Octane as runtime", OCTANE_WORKERS=4).
FROM dunglas/frankenphp:1-php8.5
RUN install-php-extensions pdo_mysql pcntl intl zip \
 && cp "$PHP_INI_DIR/php.ini-production" "$PHP_INI_DIR/php.ini"
COPY --from=composer:2 /usr/bin/composer /usr/bin/composer
WORKDIR /app
COPY . .
RUN composer install --no-dev --prefer-dist --optimize-autoloader --no-interaction
EXPOSE 8000
CMD ["sh", "-c", "php artisan config:cache && php artisan route:cache && exec php artisan octane:start --server=frankenphp --host=0.0.0.0 --port=8000 --workers=${OCTANE_WORKERS:-4}"]
