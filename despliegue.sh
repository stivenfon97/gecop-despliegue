#!/bin/sh
# Levanta GECOP: base de datos, backend, cola y nginx. Se puede ejecutar varias veces.
# Uso: sh despliegue.sh
set -eu

cd "$(dirname "$(readlink -f "$0")")"

db_dir="${GECOP_DB_DIR:-gecop-db}"
db_env="$db_dir/.env"
GECOP_DB_NETWORK="${GECOP_DB_NETWORK:-$(basename "$db_dir")_default}"
export GECOP_DB_NETWORK

fail() {
    echo "ERROR: $1" >&2
    exit 1
}

# Compose interpreta las comillas y los escapes de gecop-db/.env igual que para Postgres.
read_db_var() {
    (cd "$db_dir" && docker compose config --environment) | sed -n "s/^$1=//p" | tail -n 1
}

env_value() {
    sed -n "s/^$1=//p" .env | tail -n 1 | tr -d '\r' | sed -E "s/^(['\"])(.*)\1[[:space:]]*$/\2/"
}

env_line() {
    printf '%s="%s"\n' "$1" "$(printf '%s' "$2" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/\$/\\$/g')"
}

# Escribe un valor en .env solo si está vacío, conservando su posición en el archivo.
fill_env() {
    if [ -n "$(env_value "$1")" ]; then
        return 0
    fi

    ENV_KEY="$1" ENV_LINE="$(env_line "$1" "$2")" awk '
        index($0, ENVIRON["ENV_KEY"] "=") == 1 { print ENVIRON["ENV_LINE"]; found = 1; next }
        { print }
        END { if (!found) print ENVIRON["ENV_LINE"] }
    ' .env > .env.tmp
    mv .env.tmp .env
}

docker compose version > /dev/null 2>&1 || fail "se necesita Docker con el plugin compose."
[ -f gecop-backend/Dockerfile ] || fail "no se encontró gecop-backend/Dockerfile. Clónalo con: git clone git@github.com:stivenfon97/gecop-backend.git"
[ -f "$db_dir/compose.yml" ] || fail "no se encontró $db_dir/compose.yml. Clónalo con: git clone git@github.com:stivenfon97/gecop-db.git"

umask 077

# Solo se copia si falta: un .env existente guarda la APP_KEY y no debe reemplazarse.
if [ ! -f .env ]; then
    [ -f env.example ] || fail "no existe env.example."
    echo "==> Creando .env a partir de env.example"
    cp env.example .env
fi
chmod 600 .env

# APP_KEY se genera una sola vez: cambiarla invalidaría los datos cifrados.
fill_env APP_KEY "base64:$(head -c 32 /dev/urandom | base64)"
# JWT_SECRET firma los tokens: cambiarla invalida todas las sesiones abiertas.
fill_env JWT_SECRET "$(head -c 48 /dev/urandom | base64 | tr -d '\n')"
fill_env APP_URL "http://localhost"
# Dominio del superadministrador: el de APP_URL, sin protocolo, puerto ni ruta.
fill_env PLATFORM_DOMAIN "$(env_value APP_URL | sed -E 's#^[A-Za-z][A-Za-z0-9+.-]*://##; s#[/:?].*$##' | tr '[:upper:]' '[:lower:]')"
fill_env PASSWORD_RESET_URL "$(env_value APP_URL | sed 's#/*$##')/restablecer-contrasena"
fill_env NGINX_PORT 80
# Correo oficial provisional, hasta que salga de la tabla de configuración.
fill_env SUPPORT_EMAIL "soporte@entidad.gov.co"

if [ -z "$(env_value DB_DATABASE)" ] || [ -z "$(env_value DB_USERNAME)" ] || [ -z "$(env_value DB_PASSWORD)" ]; then
    [ -f "$db_env" ] || fail "faltan valores DB_* en .env y no existe $db_env para completarlos."
    fill_env DB_DATABASE "$(read_db_var POSTGRES_DB)"
    fill_env DB_USERNAME "$(read_db_var POSTGRES_USER)"
    fill_env DB_PASSWORD "$(read_db_var POSTGRES_PASSWORD)"
fi

for key in APP_KEY JWT_SECRET PLATFORM_DOMAIN PASSWORD_RESET_URL SUPPORT_EMAIL DB_DATABASE DB_USERNAME DB_PASSWORD; do
    [ -n "$(env_value "$key")" ] || fail "$key está vacío en .env."
done
[ "$(env_value DB_PASSWORD)" != "cambiar_esta_clave" ] || fail "DB_PASSWORD conserva el valor de ejemplo; define una clave real."

# storage del backend vive en una carpeta del servidor, no en un volumen de Docker.
storage_dir="$(env_value GECOP_STORAGE_DIR)"
storage_dir="${storage_dir:-./almacenamiento/backend}"
if [ ! -d "$storage_dir" ]; then
    echo "==> Creando $storage_dir para los archivos del backend"
    mkdir -p "$storage_dir"
    chmod 755 "$storage_dir"
    # Copia una sola vez lo que guardaba el volumen de Docker de versiones anteriores.
    if docker volume inspect gecop_backend-storage > /dev/null 2>&1; then
        echo "==> Copiando el contenido del volumen gecop_backend-storage"
        docker run --rm --entrypoint sh \
            -v gecop_backend-storage:/origen:ro -v "$(cd "$storage_dir" && pwd)":/destino \
            nginx:1.30.6-alpine -c 'cp -a /origen/. /destino/'
    fi
fi

echo "==> Base de datos"
(cd "$db_dir" && docker compose up -d --wait --no-recreate dbPostgres)

echo "==> Validando configuración de nginx"
docker compose run --rm --no-deps -T nginx nginx -t

echo "==> Backend, cola y nginx"
if ! docker compose up -d --build --wait --wait-timeout 180; then
    docker compose logs --tail=50 backend queue nginx >&2 || true
    fail "los servicios no quedaron sanos; revisa los logs anteriores."
fi

# nginx no relee sus archivos si el contenedor no se recrea.
docker compose exec -T nginx nginx -s reload

echo "==> GECOP disponible en http://localhost:$(env_value NGINX_PORT)"
docker compose ps
