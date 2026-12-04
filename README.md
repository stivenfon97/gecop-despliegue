# gecop-despliegue

Orquesta GECOP con Docker Compose. Es la única fuente de verdad del despliegue: en el servidor se clona en `/srv/gecop` y los demás repositorios **dentro** de él.

```
/srv/gecop/                 ← este repositorio
├── compose.yml             backend, cola, frontend y nginx
├── compose.dev.yml         superposición: frontend con Vite y recarga en caliente
├── despliegue.sh
├── env.example             plantilla de .env (despliegue.sh lo crea y completa)
├── nginx/conf.d/gecop.conf
├── gecop-backend/          git clone git@github.com:stivenfon97/gecop-backend.git
├── gecop-db/               git clone git@github.com:stivenfon97/gecop-db.git
└── gecop-frontend/         git clone git@github.com:Jharod3/frontend.git gecop-frontend
```

## Flujo

```
navegador ──► gecop-nginx :80 ─┬─ /api/*, /storage/*, /up ─► gecop-backend :80 (Apache + Laravel) ──┐
                               └─ todo lo demás          ─► gecop-frontend :8080 (build de React)   ├─► gecop-postgres :5432
                                                            gecop-queue (misma imagen del backend) ─┘
                               red: gecop-db_default (la crea gecop-db)
```

- **Mismo origen:** el navegador solo habla con nginx, así que no hace falta CORS y el backend no se expone. nginx conserva el `Host` porque el backend identifica la entidad por el dominio.
- Solo `gecop-nginx` publica un puerto. PostgreSQL y pgAdmin se publican en `127.0.0.1` (ver gecop-db).
- Cada repositorio tiene su propio `Dockerfile`; este repositorio no contiene código de las aplicaciones.

## Uso

```bash
sh despliegue.sh          # crea/completa .env, levanta la base y construye y levanta el resto
sh despliegue.sh dev      # igual, pero el frontend corre Vite sobre ./gecop-frontend (HMR)
sh despliegue.sh logs     # sigue los logs (o: logs backend)
sh despliegue.sh backup   # pg_dump comprimido en ./backups
```

Para actualizar: `git pull` en cada repositorio y `sh despliegue.sh`. Con `IMAGE_TAG` distinto en cada despliegue se conservan las imágenes anteriores para volver atrás.

## Producción

- `APP_URL` con el dominio público; `PLATFORM_DOMAIN` y `PASSWORD_RESET_URL` se derivan de él si están vacíos.
- TLS: pon delante un proxy (Caddy, Traefik, balanceador) apuntando a `NGINX_PORT`. Si está en el mismo servidor, `NGINX_BIND=127.0.0.1`, y configura `real_ip` y `X-Forwarded-Proto` en `nginx/conf.d/gecop.conf`.
- Incluye en los backups la base (`sh despliegue.sh backup`) y `GECOP_STORAGE_DIR`.
