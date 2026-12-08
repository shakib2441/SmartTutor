# SmartTutor Docker and CI

The Flutter app is unchanged. Docker Compose runs only the existing Node.js API and PostgreSQL; it does not deploy the mobile app or automatically execute SQL.

## Local Docker

Requires Docker with Compose v2. Create `.env.docker` from the example only if it does not already exist, then set the PostgreSQL password and `JWT_SECRET` to private local values. `JWT_SECRET` must be at least 32 characters. Do not commit `.env.docker`.

From the repository root:

```powershell
if (-not (Test-Path .env.docker)) {
    Copy-Item .env.docker.example .env.docker
} else {
    Write-Host "Keeping existing .env.docker; not overwriting it."
}
docker compose --env-file .env.docker build backend
docker compose --env-file .env.docker up -d
docker compose --env-file .env.docker ps
docker compose --env-file .env.docker logs -f backend
```

The API is available at `http://localhost:3000` (or the configured `BACKEND_PORT`); GraphQL remains at `/graphql`. Stop the services with `docker compose --env-file .env.docker down`. PostgreSQL data stays in the named `postgres_data` volume; do not use `down -v` if you need to preserve it.

Check backend and database connectivity, then the GraphQL route, with:

```powershell
Invoke-RestMethod http://localhost:3000/api/health
Invoke-RestMethod -Uri http://localhost:3000/graphql -Method Post -ContentType 'application/json' -Body '{"query":"{ __typename }"}'
```

The health endpoint runs a PostgreSQL query. The GraphQL probe confirms the existing `/graphql` route responds without changing data.

Stop the containers without deleting the database volume:

```powershell
docker compose --env-file .env.docker down
```

Android phones cannot reach the host through `localhost` or `127.0.0.1`. Run Flutter with the host machine's reachable LAN address, for example:

```powershell
flutter run --dart-define=API_BASE_URL=http://192.168.1.23:3000
```

Replace the example address with the host's LAN IP and allow inbound TCP traffic on the configured backend port in the host firewall. The app remains outside Docker.

Firebase Admin, SMTP, Twilio, and Cloudinary settings are passed to the backend at runtime from `.env.docker`; they are not copied into the image. For Firebase, Compose supports `FIREBASE_PROJECT_ID`, `FIREBASE_CLIENT_EMAIL`, and `FIREBASE_PRIVATE_KEY` (use escaped `\n` sequences in the key). If using `GOOGLE_APPLICATION_CREDENTIALS`, its value must be a path inside the container backed by a separately configured read-only bind mount; the standard Compose file does not mount credential files.

## Database migrations

Migrations are mounted read-only at `/migrations` in the database container and are never run automatically. The checked-in `*.up.sql` files are incremental changes, not a complete initial schema; some are not idempotent. Before applying any migration, back up the target database and verify that it has not already been applied. For a fresh volume, first restore or create the approved base schema, then apply only confirmed-pending migrations in order, one at a time:

```powershell
docker compose --env-file .env.docker exec db sh -c 'PGPASSWORD="$POSTGRES_PASSWORD" psql -h 127.0.0.1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" --set ON_ERROR_STOP=on --single-transaction --file=/migrations/001_add_tutor_profile_image_key.up.sql'
```

Run this only after the database is healthy; substitute the filename of a migration confirmed as pending. Do not replay all migration files against an existing database. The command uses the database container's configured credentials and wraps each migration in a transaction; Docker startup performs no schema changes.

## CI and deployment

`.github/workflows/ci.yml` runs on pushes and pull requests targeting `main`. It uses Node.js 24 to install backend dependencies and run the existing backend tests, builds the backend Docker image, and validates Compose configuration using the placeholder template. It does not publish an image, require paid services, run migrations, or deploy.

No deployment target or deployment credentials are configured, so there is no CD workflow. Configure and verify a deployment platform and its secrets before adding automated deployment.
