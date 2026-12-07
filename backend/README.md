# SmartTutor backend assistant

The tutor assistant uses a locally running Ollama model. The mobile app calls
the authenticated SmartTutor API; it never connects to Ollama directly.

## Local setup

1. Install Ollama on the machine running the backend.
2. Start Ollama and download the default model:

   ```powershell
   ollama serve
   ollama pull qwen3.5:4b
   ```

3. Configure the backend environment using `backend/.env.example` as a
   template. Keep `backend/.env` private and retain the existing PostgreSQL and
   JWT settings.
4. Start the backend from `backend`:

   ```powershell
   npm run dev
   ```

The default Ollama URL is `http://127.0.0.1:11434`. Set
`OLLAMA_BASE_URL` to the Ollama host reachable from the backend if Ollama runs
on another machine. Only the backend needs that address.

## Assistant API

`POST /api/assistant/chat` requires the existing JWT bearer token.

Request:

```json
{
  "message": "Find an HSC physics tutor in Agrabad under 5000 per month"
}
```

Messages must contain 1–1,200 characters. The assistant understands English
and Bangla. For tutor requests, it extracts supported search filters and runs
the existing PostgreSQL tutor search; tutor cards in `tutors` are returned
separately from the model-generated `answer`.

Successful responses contain `success`, `answer`, `tutors`, and `search`.
Unavailable Ollama/model responses return HTTP 503 with
`code: "ASSISTANT_UNAVAILABLE"` and a safe message. Tutor lookup failures return
HTTP 503 with `code: "TUTOR_SEARCH_UNAVAILABLE"`.

## Environment variables

| Variable | Default | Purpose |
| --- | --- | --- |
| `OLLAMA_BASE_URL` | `http://127.0.0.1:11434` | Ollama server URL, used only by the backend |
| `OLLAMA_MODEL` | `qwen3.5:4b` | Installed local Ollama model |
| `OLLAMA_TIMEOUT_MS` | `120000` | Timeout for each Ollama request (1,000–120,000 ms) |

The assistant does not use a hosted AI service.

## Firebase phone verification

Registration now requires a Firebase Phone Authentication ID token in
`firebase_phone_id_token`. The backend verifies it with Firebase Admin
(`verifyIdToken` with revocation checking enabled), reads the verified
`phone_number` claim, normalizes it to Bangladesh E.164 form, and requires it
to match the submitted registration number. The verified claim is what is
stored in PostgreSQL. Email OTP verification remains independently required.
Firebase credentials are server-only; never use an Admin service-account key
in Flutter.

1. Select the same Firebase project used by the mobile app and note its project
   ID.
2. Set `FIREBASE_PROJECT_ID` in the backend environment.
3. Configure Google Application Default Credentials, for example by setting
   `GOOGLE_APPLICATION_CREDENTIALS` to an absolute path outside the repository
   for a Firebase service-account JSON file. To create one, open Firebase
   **Project settings → Service accounts → Firebase Admin SDK → Generate new
   private key**, then store that file outside the repository. Alternatively,
   set both `FIREBASE_CLIENT_EMAIL` and `FIREBASE_PRIVATE_KEY` in the backend
   environment (represent newlines in the key as `\\n`). Never commit the
   service-account JSON or private key.
4. Keep the existing PostgreSQL, `JWT_SECRET`, and SMTP settings configured.

The backend returns a safe unavailable response if Firebase Admin configuration
is missing. Firebase Admin credentials are not stored in PostgreSQL. Existing
`phone_otp_codes` migration history is retained, but this table is no longer
used by registration and does not need to be migrated or deleted.

## GraphQL tutor profile mutations

`POST /graphql` retains the public tutor queries. The `createTutor`,
`updateTutor`, and `deleteTutor` mutations require a valid SmartTutor JWT
belonging to a tutor account. Creation takes profile details in an
`CreateTutorInput`; the account name and location are taken from the authenticated
user record. Updates and deletion are limited to the tutor profile owned by
that account. `deleteTutor` safely deactivates the profile by setting
`is_available` to false; it does not delete the profile or its related records.
