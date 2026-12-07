# SmartTutor Docker and CI

The Flutter app is unchanged. Docker Compose runs only the existing Node.js API and PostgreSQL; it does not deploy the mobile app or automatically execute SQL.

## Local Docker

Requires Docker with Compose v2. Copy `.env.docker.example` to `.env.docker`, then replace the PostgreSQL password and `JWT_SECRET` with private local values. `JWT_SECRET` must be at least 32 characters. Do not commit `.env.docker`.

From the repository root:

```powershell
Copy-Item .env.docker.example .env.docker
docker compose --env-file .env.docker up --build -d
docker compose --env-file .env.docker ps
docker compose --env-file .env.docker logs -f backend
```

The API is available at `http://localhost:3000` (or the configured `BACKEND_PORT`). Stop the services with `docker compose --env-file .env.docker down`. PostgreSQL data stays in the named `postgres_data` volume; do not use `down -v` if you need to preserve it. Migrations are mounted read-only at `/migrations` in the database container and are not run on startup.

## Database migrations

Review and back up the target database before applying SQL. The checked-in files in `backend/migrations` are incremental changes, not a complete initial schema. For a fresh volume, first restore or create the approved base schema; then review and apply the existing `*.up.sql` migrations in order, one at a time. For example, after the database is healthy and the base schema exists:

```powershell
docker compose --env-file .env.docker exec db sh -c 'PGPASSWORD="$POSTGRES_PASSWORD" psql -h 127.0.0.1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 -f /migrations/001_add_tutor_profile_image_key.up.sql'
```

Run this after the database is healthy, and repeat only for migrations confirmed as pending (changing the filename). The command uses the DB container's configured credentials; no migration or destructive database operation is run automatically.

## CI and deployment

`.github/workflows/ci.yml` runs on pushes and pull requests targeting `main`. It uses Node.js 24 to install backend dependencies and run the existing backend tests, builds the backend Docker image, and validates Compose configuration using the placeholder template. It does not publish an image, require paid services, run migrations, or deploy.

No deployment target or deployment credentials are configured, so there is no CD workflow. Configure and verify a deployment platform and its secrets before adding automated deployment.
