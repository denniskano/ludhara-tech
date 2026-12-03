#!/usr/bin/env bash
# Borra el conector, Tableflow Iceberg, los tópicos, los subjects,
# las API keys de Kafka y de Tableflow, y la provider integration
# de esta POC. No toca el environment, el cluster, la POC Delta ni la de Polaris.
set -euo pipefail

ENV="${CONFLUENT_ENV_ID:-env-3r253o}"
CLUSTER="${KAFKA_CLUSTER_ID:-lkc-2ryr1m}"
TOPIC="${KAFKA_TOPIC:-rdv-iceberg-transactions}"
DLQ="${TABLEFLOW_DLQ:-rdv-iceberg-tableflow-dlq}"
CONNECTOR_NAME="${CONNECTOR_NAME:-datagen-iceberg-demo}"
INTEGRATION_NAME="${PROVIDER_INTEGRATION_NAME:-tableflow-iceberg-demo}"

ROOT="$(cd "$(dirname "$0")" && pwd)"
SALIDAS="$ROOT/salidas.env"
DATAGEN_JSON="$ROOT/datagen.json"
CATALOGO_ENV="$ROOT/../motores/catalogo.env"

for cmd in confluent jq; do
  command -v "$cmd" >/dev/null || { echo "Falta $cmd." >&2; exit 1; }
done

if [[ ! -f "$SALIDAS" ]]; then
  echo "No está $SALIDAS. No hay una POC registrada por desplegar.sh." >&2
  exit 1
fi

# shellcheck disable=SC1090
source "$SALIDAS"
TOPIC="${KAFKA_TOPIC:-$TOPIC}"
DLQ="${TABLEFLOW_DLQ:-$DLQ}"
ENV="${CONFLUENT_ENV_ID:-$ENV}"
CLUSTER="${KAFKA_CLUSTER_ID:-$CLUSTER}"
CONNECTOR_NAME="${CONNECTOR_NAME:-$CONNECTOR_NAME}"
INTEGRATION_NAME="${PROVIDER_INTEGRATION_NAME:-$INTEGRATION_NAME}"

if [[ "$TOPIC" != "rdv-iceberg-transactions" || "$DLQ" != "rdv-iceberg-tableflow-dlq" \
  || "$CONNECTOR_NAME" != "datagen-iceberg-demo" \
  || "$INTEGRATION_NAME" != "tableflow-iceberg-demo" ]]; then
  echo "salidas.env no es de esta POC. No borro nada." >&2
  exit 1
fi

solo_json() {
  printf '%s\n' "$1" | awk 'BEGIN{p=0} /^[\[{]/{p=1} p{print}'
}

if [[ -z "${CONNECTOR_ID:-}" ]]; then
  json="$(confluent connect cluster list --cluster "$CLUSTER" --environment "$ENV" -o json 2>/dev/null || true)"
  json="$(solo_json "$json")"
  if [[ -n "$json" ]]; then
    CONNECTOR_ID="$(printf '%s' "$json" | jq -r --arg n "$CONNECTOR_NAME" '
      (if type == "array" then . elif .data then .data else [] end)
      | map(select(.name == $n or (.info.name // "") == $n)) | .[0].id // empty')"
  fi
fi

if [[ -n "${CONNECTOR_ID:-}" ]]; then
  echo "Borrando el conector $CONNECTOR_ID..."
  confluent connect cluster delete "$CONNECTOR_ID" --force --cluster "$CLUSTER" --environment "$ENV"
fi

if confluent tableflow topic describe "$TOPIC" --cluster "$CLUSTER" --environment "$ENV" -o json >/dev/null 2>&1; then
  echo "Deshabilitando Tableflow en $TOPIC..."
  confluent tableflow topic disable "$TOPIC" --force --cluster "$CLUSTER" --environment "$ENV"
fi

for t in "$TOPIC" "$DLQ"; do
  if confluent kafka topic describe "$t" --cluster "$CLUSTER" --environment "$ENV" -o json >/dev/null 2>&1; then
    echo "Borrando el tópico $t..."
    confluent kafka topic delete "$t" --force --cluster "$CLUSTER" --environment "$ENV"
  fi
done

borrar_subject() {
  local subject="$1"
  if confluent schema-registry schema describe \
    --subject "$subject" --version latest --environment "$ENV" >/dev/null 2>&1; then
    echo "Borrando el subject $subject..."
    confluent schema-registry schema delete \
      --subject "$subject" --version all --environment "$ENV" --force
  fi
  confluent schema-registry schema delete \
    --subject "$subject" --version all --environment "$ENV" --permanent --force >/dev/null 2>&1 || true
}

borrar_subject "${TOPIC}-value"
borrar_subject "${TOPIC}-key"

if [[ -n "${PROVIDER_INTEGRATION_ID:-}" ]]; then
  json="$(confluent provider-integration v2 describe "$PROVIDER_INTEGRATION_ID" --environment "$ENV" -o json 2>/dev/null || true)"
  json="$(solo_json "$json")"
  if [[ -n "$json" ]]; then
    nombre="$(printf '%s' "$json" | jq -r '.display_name // .name // empty')"
    if [[ "$nombre" != "$INTEGRATION_NAME" ]]; then
      echo "La provider integration $PROVIDER_INTEGRATION_ID se llama ${nombre:-sin nombre}. No la borro." >&2
      exit 1
    fi
    echo "Borrando la provider integration $PROVIDER_INTEGRATION_ID..."
    confluent provider-integration v2 delete "$PROVIDER_INTEGRATION_ID" --force --environment "$ENV"
  fi
fi

if [[ -n "${KAFKA_API_KEY:-}" ]] && confluent api-key describe "$KAFKA_API_KEY" -o json >/dev/null 2>&1; then
  echo "Borrando la API key de Kafka..."
  confluent api-key delete "$KAFKA_API_KEY" --force
fi
if [[ -n "${TABLEFLOW_API_KEY:-}" ]] && confluent api-key describe "$TABLEFLOW_API_KEY" -o json >/dev/null 2>&1; then
  echo "Borrando la API key de Tableflow..."
  confluent api-key delete "$TABLEFLOW_API_KEY" --force
fi

rm -f "$SALIDAS" "$DATAGEN_JSON" "$CATALOGO_ENV"
echo "Confluent de esta POC quedó limpio. El cluster $CLUSTER sigue."
echo "Siguiente, si también quieres bajar Azure:"
echo "  $ROOT/../motores/desaprovisionar.sh"
echo "  $ROOT/../azure/desaprovisionar.sh"
