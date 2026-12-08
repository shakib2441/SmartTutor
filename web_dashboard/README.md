# SmartTutor Web Dashboard

A lightweight Vite and vanilla JavaScript dashboard that uses the existing SmartTutor REST API. Styling is written in SCSS and compiled by Vite.

## Requirements

- Node.js 20.19+ or 22.12+
- The SmartTutor backend and its PostgreSQL database running separately

## Run locally on Windows

In PowerShell, from the project root:

```powershell
Copy-Item web_dashboard\.env.example web_dashboard\.env.local
Set-Location web_dashboard
npm.cmd install
npm.cmd run dev
```

Open the local URL printed by Vite. By default, API requests are proxied to `http://127.0.0.1:3000`; set `SMARTTUTOR_API_PROXY` in `.env.local` if the backend listens elsewhere. Keep `VITE_API_BASE_URL` empty for the local proxy.

The backend must be configured and started independently from `backend`. Its JWT secret, database credentials, and other private configuration belong only in the backend environment; do not copy them into this dashboard.

## Build and preview

```powershell
npm.cmd run build
npm.cmd run preview
```

The build imports `src/styles.scss`, so a successful Vite build also verifies SCSS compilation. The generated static site is written to `dist`.

## API configuration and access

`VITE_API_BASE_URL` optionally sets the API origin, for example `https://api.example.test`. Vite substitutes `VITE_*` values into the browser build; never put secrets in these variables. For a different-origin production API, configure the API host with an explicit allowed web origin or deploy the dashboard behind a same-origin reverse proxy. The existing backend does not configure REST CORS for arbitrary web origins.

Sign-in uses the existing `/api/auth/login` endpoint. The token is held in the current browser tab's `sessionStorage` and sent as a Bearer token to existing authenticated endpoints. Sign out clears it.

Tutor listings use `/api/tutors`; the dashboard shows the signed-in student's own record from `/api/auth/me` and does not expose a student directory. The backend has no student-directory endpoint or admin role. Reports use the existing role-scoped PDF endpoints. No API routes or database schema are added.
