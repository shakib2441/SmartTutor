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

No hosted AI service or additional Node package is used.
