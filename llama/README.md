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

## Monitorización y alertas

`llama-swap-alert.sh` vigila `127.0.0.1:9292/metrics` y `/v1/models` y avisa de seis condiciones:

| id | Condición |
|---|---|
| `down` | llama-swap no responde (`ALERT_PROBE_RETRIES` ejecuciones seguidas) |
| `vram_high` | VRAM de la GPU >= `ALERT_VRAM_PCT` durante `ALERT_CONSECUTIVE` lecturas |
| `swap` | `llamaswap_swap_used_bytes` > `ALERT_SWAP_BYTES` |
| `gpu_temp` | temperatura de GPU > `ALERT_GPU_TEMP_C` |
| `model_stuck` | un modelo lleva `loaded` sin actividad más de `ALERT_LOADED_MAX_SECONDS` |
| `restarted` | cambia el arranque del contenedor (`ActiveEnterTimestamp`) |

`model_stuck` usa la última fila de `LLAMA_SWAP_ACTIVITY_URL` (`/api/metrics/activity?limit=500`) para cada modelo cargado; si no hay actividad registrada, cae al instante en que el script lo vio cargado. El TTL de llama-swap (600 s) descarga un modelo inactivo, así que 1800 s sin actividad apuntan a TTL roto o carga colgada, no a uso prolongado.
`~/.local/state/llama-swap-alert/state.json` y se escribe de forma atómica.

### Instalación

```bash
ln -sfn /data/podman-quadlets/llama/llama-swap-alert.service ~/.config/systemd/user/
ln -sfn /data/podman-quadlets/llama/llama-swap-alert.timer   ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now llama-swap-alert.timer
systemctl --user list-timers llama-swap-alert.timer
```

Las unidades van en `~/.config/systemd/user/`, **no** en `~/.config/containers/systemd/`
(ese directorio es solo para quadlets). Los umbrales se editan en
`llama/llama-swap-alert.env` (`EnvironmentFile` de la unidad).

### Operación

```bash
systemctl --user start llama-swap-alert.service   # ejecución manual
journalctl --user -u llama-swap-alert -n 20
llama/llama-swap-alert.sh --print-state
llama/llama-swap-alert.sh --reset-state           # re-arma todas las alarmas
systemctl --user stop llama-swap-alert.timer      # silenciar
```

Notificación: `notify-send` si hay sesión gráfica, si no `logger -t llama-swap-alert`
(journal). Con `NTFY_URL` definido se envía además un POST con el mensaje.

### Tests

```bash
bash llama/test-alert.sh
```

27 comprobaciones sin red: usa `llama/fixtures/` y `LLAMA_SWAP_TEST_FIXTURES`.
Para simular a mano: `LLAMA_SWAP_TEST_FIXTURES=llama/fixtures ALERT_NOTIFY=stdout llama/llama-swap-alert.sh --check`
(requiere `llama/fixtures/metrics.txt` y `models.json`, por lo que hay que copiarlos con esos nombres).

`model_stuck` depende de `/api/metrics/activity`, que conserva solo las últimas peticiones
(`metricsMaxInMemory`); si la fila se purgó, cae al `loaded_since` local y no avisa.