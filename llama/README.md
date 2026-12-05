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

## Embeddings (bge-m3)

Contenedor `llama-embed` (mismo directorio, quadlet `llama-embed.container`),
siempre residente e independiente de llama-swap: expone `http://127.0.0.1:9093`
con `llama-server --embeddings --pooling cls`, mientras llama-swap sigue
sirviendo solo chat en `:9292`. Reutiliza el GGUF de `bge-m3` del volumen
`ollama-data` montado RO en `/ollama`. Coste: ~+0,75 GB de VRAM.

```bash
curl http://127.0.0.1:9093/v1/embeddings -H 'Content-Type: application/json' \
  -d '{"model":"bge-m3","input":"hola"}'
```

> Con `ollama.service` retirado, conserva el volumen `ollama-data`: de ahí salen
> los GGUF de llama-swap y de `llama-embed`.

Ollama sigue vivo de forma transitoria (fase 1) para los consumidores de su API
nativa (`/api/chat`); se retira en la fase 2.
