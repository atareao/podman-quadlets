# llama-swap

Servidor local OpenAI-compatible en `127.0.0.1:9292` que arranca y para
`llama-server` bajo demanda (un modelo a la vez en la GPU).

- Imagen: `ghcr.io/mostlygeek/llama-swap:unified-cuda13` (llama.cpp + llama-swap).
- Modelos: reutiliza los GGUF del volumen `ollama-data` (montado read-only en
  `/ollama`), sin duplicar disco.
- Extra: `/data/models` montado en `/models-extra` (Qwen4 REAP50 16 GB).
- Config: `config.yaml` (hot-reload con `LLAMA_SWAP_WATCH_CONFIG=true`).
- UI y métricas: `http://127.0.0.1:9292/ui` y `/metrics`.

## Uso

```bash
curl http://127.0.0.1:9292/v1/models
curl http://127.0.0.1:9292/v1/chat/completions -H 'Content-Type: application/json' \
  -d '{"model":"qwen3:8b-nothink","messages":[{"role":"user","content":"Hola"}],"max_tokens":100}'
```

Ollama sigue vivo para los consumidores de su API nativa (`/api/chat`).
