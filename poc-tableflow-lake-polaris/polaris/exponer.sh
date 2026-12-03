#!/usr/bin/env bash
# Publica el Polaris local con un túnel HTTPS de Cloudflare, sin cuenta.
# Confluent Cloud llama a esa URL. Cambia POLARIS_ENDPOINT en ../polaris.env.
# La URL cambia cada vez que se abre el túnel. Si la catalog integration
# ya se creó con otra, hay que borrarla y volver a correr --polaris.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
POLARIS_ENV="$ROOT/../polaris.env"
LOG="$ROOT/tunnel.log"
PID="$ROOT/tunnel.pid"

CLOUDFLARED="$(command -v cloudflared || true)"
if [[ -z "$CLOUDFLARED" ]]; then
  for candidato in /opt/homebrew/bin/cloudflared /usr/local/bin/cloudflared; do
    [[ -x "$candidato" ]] && CLOUDFLARED="$candidato" && break
  done
fi
if [[ -z "$CLOUDFLARED" ]]; then
  echo "Falta cloudflared. En esta Mac: brew install cloudflared" >&2
  exit 1
fi
[[ -f "$POLARIS_ENV" ]] || { echo "No está $POLARIS_ENV. Primero corre ./desplegar.sh." >&2; exit 1; }

if ! curl -sf "http://127.0.0.1:8182/q/health" >/dev/null; then
  echo "Polaris no responde en el puerto 8181. Corre ./desplegar.sh." >&2
  exit 1
fi

if [[ -f "$PID" ]] && kill -0 "$(cat "$PID")" 2>/dev/null; then
  echo "El túnel ya está en marcha (pid $(cat "$PID")). Uso la URL de su log."
else
  echo "Abriendo el túnel hacia http://127.0.0.1:8181 ..."
  # Vaciar el log antes de arrancar: si no, se lee la URL del túnel anterior.
  : >"$LOG"
  # Sesión propia: no muere cuando se cierra la terminal que lo lanzó.
  python3 - "$CLOUDFLARED" "$LOG" <<'PY' &
import os, sys
binary, log_path = sys.argv[1:]
log = os.open(log_path, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o644)
devnull = os.open(os.devnull, os.O_RDONLY)
os.dup2(devnull, 0)
os.dup2(log, 1)
os.dup2(log, 2)
os.close(devnull)
os.close(log)
os.setsid()
os.execv(binary, [binary, "tunnel", "--url", "http://127.0.0.1:8181", "--no-autoupdate"])
PY
  echo $! >"$PID"
  disown "$!" 2>/dev/null || true
fi

url=""
for _ in $(seq 1 30); do
  url="$(grep -oE 'https://[A-Za-z0-9-]+\.trycloudflare\.com' "$LOG" | head -n 1 || true)"
  [[ -n "$url" ]] && break
  sleep 1
done
if [[ -z "$url" ]]; then
  echo "El túnel no publicó una URL. Revisa $LOG." >&2
  exit 1
fi

endpoint="${url}/api/catalog"
python3 - "$POLARIS_ENV" "$endpoint" <<'PY'
import pathlib, sys
path, endpoint = sys.argv[1:]
file = pathlib.Path(path)
lines = file.read_text().splitlines()
out = []
found = False
for line in lines:
    if line.startswith("POLARIS_ENDPOINT="):
        out.append("POLARIS_ENDPOINT='" + endpoint.replace("'", "'\\''") + "'")
        found = True
    else:
        out.append(line)
if not found:
    raise SystemExit("polaris.env no tiene POLARIS_ENDPOINT")
file.write_text("\n".join(out) + "\n")
PY

echo
echo "Endpoint público: $endpoint"
echo "Quedó en $POLARIS_ENV. El proceso del túnel es $(cat "$PID")."
echo "Sigue con ./confluent/desplegar.sh --polaris cuando el tópico ya tenga table location."
echo "Al cerrar la máquina o correr ./desaprovisionar.sh, esta URL deja de servir."
