#!/usr/bin/env bash
# Apaga el Polaris local, el túnel y borra el secreto de root.
# Si polaris.env apunta a este servidor, también lo borra.
# No toca Azure ni Confluent.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
POLARIS_ENV="$ROOT/../polaris.env"
ROOT_ENV="$ROOT/root.env"
PID="$ROOT/tunnel.pid"

if [[ -f "$PID" ]]; then
  if kill -0 "$(cat "$PID")" 2>/dev/null; then
    kill "$(cat "$PID")" 2>/dev/null || true
    echo "Túnel detenido."
  fi
  rm -f "$PID"
fi

if command -v docker >/dev/null; then
  if [[ -f "$ROOT_ENV" ]]; then
    docker compose --env-file "$ROOT_ENV" -f "$ROOT/compose.yml" -p tableflow-polaris down -v
  else
    POLARIS_ROOT_SECRET=apagado docker compose -f "$ROOT/compose.yml" -p tableflow-polaris down -v
  fi
  echo "Contenedor de Polaris apagado."
fi

rm -f "$ROOT_ENV" "$ROOT/tunnel.log"

if [[ -f "$POLARIS_ENV" ]]; then
  endpoint="$(grep '^POLARIS_ENDPOINT=' "$POLARIS_ENV" | head -n 1 || true)"
  case "$endpoint" in
    *127.0.0.1*|*localhost*|*trycloudflare.com*)
      rm -f "$POLARIS_ENV"
      echo "polaris.env borrado: apuntaba a este Polaris local."
      ;;
    *)
      echo "polaris.env apunta a otro servidor. Lo dejo."
      ;;
  esac
fi

echo "Listo. El catálogo en memoria ya no existe."
