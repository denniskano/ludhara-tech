#!/usr/bin/env bash
# Habilita Tableflow en Iceberg sobre el cluster Basic público de eastus2.
# El catálogo es el Iceberg REST de Tableflow. No crea una catalog integration.
#
#   ./desplegar.sh
#       Crea la provider integration tableflow-iceberg-demo e imprime el Application ID.
#       También crea la API key de Kafka de esta POC.
#
#   ./desplegar.sh --cerrar
#       Crea el tópico, Datagen TRANSACTIONS en AVRO, habilita Tableflow en ICEBERG
#       y, cuando la table location ya existe, espera 1 minuto y pausa Datagen.
#
#   ./desplegar.sh --pausar
#   ./desplegar.sh --reanudar
#
#   ./desplegar.sh --catalogo
#       Crea la API key de Tableflow y escribe la URI del catálogo REST en
#       ../motores/catalogo.env. El secret no se imprime.
set -euo pipefail

ENV="${CONFLUENT_ENV_ID:-env-3r253o}"
CLUSTER="${KAFKA_CLUSTER_ID:-lkc-2ryr1m}"
TOPIC="${KAFKA_TOPIC:-rdv-iceberg-transactions}"
DLQ="${TABLEFLOW_DLQ:-rdv-iceberg-tableflow-dlq}"
CONNECTOR_NAME="${CONNECTOR_NAME:-datagen-iceberg-demo}"
INTEGRATION_NAME="${PROVIDER_INTEGRATION_NAME:-tableflow-iceberg-demo}"
REGION="${TABLEFLOW_REGION:-eastus2}"
CLOUD="${TABLEFLOW_CLOUD:-azure}"

ROOT="$(cd "$(dirname "$0")" && pwd)"
SALIDAS="$ROOT/salidas.env"
DATAGEN_JSON="$ROOT/datagen.json"
AZURE_SALIDAS="$ROOT/../azure/salidas.env"
CATALOGO_ENV="$ROOT/../motores/catalogo.env"

for cmd in confluent jq; do
  command -v "$cmd" >/dev/null || { echo "Falta $cmd." >&2; exit 1; }
done

if [[ "$TOPIC" != "rdv-iceberg-transactions" || "$INTEGRATION_NAME" != "tableflow-iceberg-demo" ]]; then
  echo "Este script solo opera la POC Iceberg (rdv-iceberg-transactions)." >&2
  exit 1
fi

ACCION="abrir"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --cerrar) ACCION="cerrar"; shift ;;
    --pausar) ACCION="pausar"; shift ;;
    --reanudar) ACCION="reanudar"; shift ;;
    --catalogo) ACCION="catalogo"; shift ;;
    *) echo "Uso: $0 [--cerrar | --pausar | --reanudar | --catalogo]" >&2; exit 1 ;;
  esac
done

PROVIDER_INTEGRATION_ID=""
KAFKA_API_KEY=""
KAFKA_API_SECRET=""
TABLEFLOW_API_KEY=""
TABLEFLOW_API_SECRET=""
TABLEFLOW_REST_URI=""
CONNECTOR_ID=""
DATAGEN_PAUSADO=0
AZURE_TENANT_ID=""
AZURE_STORAGE_ACCOUNT=""
AZURE_CONTAINER=""

guardar() {
  umask 077
  {
    printf 'CONFLUENT_ENV_ID=%s\n' "$ENV"
    printf 'KAFKA_CLUSTER_ID=%s\n' "$CLUSTER"
    printf 'KAFKA_TOPIC=%s\n' "$TOPIC"
    printf 'TABLEFLOW_DLQ=%s\n' "$DLQ"
    printf 'CONNECTOR_NAME=%s\n' "$CONNECTOR_NAME"
    printf 'PROVIDER_INTEGRATION_NAME=%s\n' "$INTEGRATION_NAME"
    printf 'PROVIDER_INTEGRATION_ID=%s\n' "$PROVIDER_INTEGRATION_ID"
    printf 'KAFKA_API_KEY=%s\n' "$KAFKA_API_KEY"
    printf 'KAFKA_API_SECRET=%s\n' "$KAFKA_API_SECRET"
    printf 'TABLEFLOW_API_KEY=%s\n' "$TABLEFLOW_API_KEY"
    printf 'TABLEFLOW_API_SECRET=%s\n' "$TABLEFLOW_API_SECRET"
    printf 'TABLEFLOW_REST_URI=%s\n' "$TABLEFLOW_REST_URI"
    printf 'CONNECTOR_ID=%s\n' "$CONNECTOR_ID"
    printf 'DATAGEN_PAUSADO=%s\n' "$DATAGEN_PAUSADO"
  } >"$SALIDAS"
  chmod 600 "$SALIDAS"
}

cargar() {
  if [[ -f "$SALIDAS" ]]; then
    # shellcheck disable=SC1090
    source "$SALIDAS"
  fi
}

solo_json() {
  printf '%s\n' "$1" | awk 'BEGIN{p=0} /^[\[{]/{p=1} p{print}'
}

campo() {
  printf '%s' "$1" | jq -r "$2"
}

leer_azure() {
  if [[ ! -f "$AZURE_SALIDAS" ]]; then
    echo "No está $AZURE_SALIDAS. Corre primero ../azure/desplegar.sh." >&2
    exit 1
  fi
  # shellcheck disable=SC1090
  source "$AZURE_SALIDAS"
  if [[ "$AZURE_CONTAINER" != "rdv-iceberg" || "$AZURE_RESOURCE_GROUP" != "rg-tableflow-iceberg-demo" ]]; then
    echo "azure/salidas.env no es de esta POC." >&2
    exit 1
  fi
}

sesion() {
  local nombre
  nombre="$(confluent context list -o json 2>/dev/null | jq -r '.[] | select(.is_current==true) | .name')"
  if [[ "$nombre" != login-dennispaitan@bcp.com.pe-* ]]; then
    echo "La sesión de Confluent no es dennispaitan@bcp.com.pe (ahora: ${nombre:-ninguna})." >&2
    echo "  confluent login --no-browser" >&2
    echo "El correo es dennispaitan@bcp.com.pe. La URL de SSO aparece después del correo." >&2
    exit 1
  fi
}

describe_integracion() {
  local raw
  raw="$(confluent provider-integration v2 describe "$PROVIDER_INTEGRATION_ID" --environment "$ENV" -o json 2>/dev/null || true)"
  solo_json "$raw"
}

estado_de() {
  campo "$1" 'if (.status | type) == "string" then .status elif (.status | type) == "object" then (.status.phase // .status.status // empty) else empty end'
}

app_id_de() {
  campo "$1" '.config.confluent_multi_tenant_app_id // .confluent_multi_tenant_app_id // empty'
}

buscar_integracion() {
  local json
  json="$(confluent provider-integration v2 list --cloud azure --environment "$ENV" -o json 2>/dev/null || true)"
  json="$(solo_json "$json")"
  [[ -n "$json" ]] || return 0
  printf '%s' "$json" | jq -r --arg n "$INTEGRATION_NAME" '
    (if type == "array" then . elif .data then .data else [] end)
    | map(select((.display_name // .name // "") == $n)) | .[0].id // empty'
}

asegurar_kafka_key() {
  if [[ -n "$KAFKA_API_KEY" && -n "$KAFKA_API_SECRET" ]]; then
    return 0
  fi
  echo "Creando la API key de Kafka para $CONNECTOR_NAME..."
  local json
  json="$(solo_json "$(confluent api-key create --resource "$CLUSTER" --description "$CONNECTOR_NAME" --environment "$ENV" -o json)")"
  KAFKA_API_KEY="$(campo "$json" '.api_key // .key // empty')"
  KAFKA_API_SECRET="$(campo "$json" '.api_secret // .secret // empty')"
  if [[ -z "$KAFKA_API_KEY" || -z "$KAFKA_API_SECRET" ]]; then
    echo "No pude leer la API key de Kafka." >&2
    exit 1
  fi
  guardar
  echo "API key de Kafka: $KAFKA_API_KEY. El secret quedó en $SALIDAS."
}

buscar_conector() {
  local json
  json="$(confluent connect cluster list --cluster "$CLUSTER" --environment "$ENV" -o json 2>/dev/null || true)"
  json="$(solo_json "$json")"
  [[ -n "$json" ]] || return 0
  printf '%s' "$json" | jq -r --arg n "$CONNECTOR_NAME" '
    (if type == "array" then . elif .data then .data else [] end)
    | map(select(.name == $n or (.info.name // "") == $n)) | .[0].id // empty'
}

esperar_esquema() {
  local i
  for i in $(seq 1 24); do
    if confluent schema-registry schema describe \
      --subject "${TOPIC}-value" --version latest --environment "$ENV" >/dev/null 2>&1; then
      echo "El subject ${TOPIC}-value ya está en Schema Registry."
      return 0
    fi
    sleep 10
  done
  return 1
}

tableflow_json() {
  solo_json "$(confluent tableflow topic describe "$TOPIC" --cluster "$CLUSTER" --environment "$ENV" -o json 2>/dev/null || true)"
}

ruta_de() {
  campo "$1" '.spec.storage.table_path // .storage.table_path // .table_path // empty'
}

formatos_de() {
  campo "$1" '
    (.spec.table_formats // .table_formats // .spec.config.table_formats // empty)
    | if type == "array" then join(",") else tostring end'
}

abrir() {
  leer_azure
  sesion

  if [[ -z "$PROVIDER_INTEGRATION_ID" ]]; then
    PROVIDER_INTEGRATION_ID="$(buscar_integracion || true)"
  fi

  local json
  if [[ -z "$PROVIDER_INTEGRATION_ID" ]]; then
    echo "Creando la provider integration $INTEGRATION_NAME..."
    json="$(solo_json "$(confluent provider-integration v2 create "$INTEGRATION_NAME" --cloud azure --environment "$ENV" -o json)")"
    PROVIDER_INTEGRATION_ID="$(campo "$json" '.id // empty')"
  else
    echo "La provider integration ya existe: $PROVIDER_INTEGRATION_ID"
  fi

  if [[ -z "$PROVIDER_INTEGRATION_ID" ]]; then
    echo "El CLI no devolvió el id de la integración." >&2
    exit 1
  fi

  json="$(describe_integracion)"
  local nombre
  nombre="$(campo "$json" '.display_name // .name // empty')"
  if [[ "$nombre" != "$INTEGRATION_NAME" ]]; then
    echo "La integración $PROVIDER_INTEGRATION_ID se llama ${nombre:-sin nombre}, no $INTEGRATION_NAME." >&2
    exit 1
  fi

  local estado
  estado="$(estado_de "$json")"
  if [[ "$estado" == "DRAFT" || -z "$estado" ]]; then
    echo "Asignando el tenant $AZURE_TENANT_ID..."
    if ! confluent provider-integration v2 update "$PROVIDER_INTEGRATION_ID" \
      --azure-tenant-id "$AZURE_TENANT_ID" --environment "$ENV" -o json >/dev/null; then
      echo "No se pudo guardar el tenant. Sigo si la integración ya lo tiene." >&2
    fi
    json="$(describe_integracion)"
    estado="$(estado_de "$json")"
  fi

  local app
  app="$(app_id_de "$json")"
  guardar
  if [[ -z "$app" ]]; then
    echo "La integración $PROVIDER_INTEGRATION_ID no trajo el Application ID." >&2
    exit 1
  fi

  echo
  echo "Application ID de esta POC: $app"
  echo "Ciérralo en Azure. Crea el service principal y los dos roles sobre la cuenta de esta POC:"
  echo "  $ROOT/../azure/desplegar.sh --app-id $app"
  echo
  echo "Estado de la integración: ${estado:-desconocido}."
  echo "Espera unos 3 minutos y corre:"
  echo "  $ROOT/desplegar.sh --cerrar"
}

cerrar() {
  leer_azure
  sesion
  cargar
  if [[ -z "$PROVIDER_INTEGRATION_ID" ]]; then
    echo "No hay provider integration. Corre primero $ROOT/desplegar.sh." >&2
    exit 1
  fi
  local json estado
  json="$(describe_integracion)"
  estado="$(estado_de "$json")"
  if [[ "$estado" == "DRAFT" ]]; then
    echo "La integración sigue en DRAFT. Termina el acceso en Azure y espera unos 3 minutos:" >&2
    echo "  $ROOT/../azure/desplegar.sh --app-id $(app_id_de "$json")" >&2
    exit 1
  fi

  echo "Creando el tópico $TOPIC..."
  confluent kafka topic create "$TOPIC" \
    --if-not-exists --partitions 1 --config cleanup.policy=delete \
    --cluster "$CLUSTER" --environment "$ENV"
  confluent kafka topic create "$DLQ" \
    --if-not-exists --partitions 1 --config cleanup.policy=delete \
    --cluster "$CLUSTER" --environment "$ENV"

  asegurar_kafka_key
  CONNECTOR_ID="$(buscar_conector || true)"
  if [[ -z "$CONNECTOR_ID" ]]; then
    echo "Creando el conector $CONNECTOR_NAME (quickstart TRANSACTIONS, AVRO)..."
    jq -n \
      --arg name "$CONNECTOR_NAME" \
      --arg topic "$TOPIC" \
      --arg key "$KAFKA_API_KEY" \
      --arg secret "$KAFKA_API_SECRET" \
      '{name: $name, config: {
          "connector.class": "DatagenSource",
          name: $name,
          "kafka.auth.mode": "KAFKA_API_KEY",
          "kafka.api.key": $key,
          "kafka.api.secret": $secret,
          "kafka.topic": $topic,
          "output.data.format": "AVRO",
          quickstart: "TRANSACTIONS",
          "schema.keyfield": "transaction_id",
          "tasks.max": "1",
          "max.interval": "5000"
        }}' >"$DATAGEN_JSON"
    chmod 600 "$DATAGEN_JSON"
    local creado
    creado="$(solo_json "$(confluent connect cluster create --config-file "$DATAGEN_JSON" \
      --cluster "$CLUSTER" --environment "$ENV" -o json)")"
    CONNECTOR_ID="$(campo "$creado" '.id // empty')"
    DATAGEN_PAUSADO=0
    guardar
  else
    echo "El conector ya existe: $CONNECTOR_ID"
  fi

  echo "Esperando el esquema del value. No se registra a mano."
  if ! esperar_esquema; then
    echo "El subject ${TOPIC}-value no apareció. Revisa el conector y vuelve a correr --cerrar." >&2
    exit 1
  fi

  json="$(tableflow_json)"
  if [[ -z "$json" ]]; then
    echo "Habilitando Tableflow en Iceberg..."
    json="$(solo_json "$(confluent tableflow topic enable "$TOPIC" \
      --cluster "$CLUSTER" --environment "$ENV" \
      --storage-type AzureDataLakeStorageGen2 \
      --provider-integration "$PROVIDER_INTEGRATION_ID" \
      --storage-account-name "$AZURE_STORAGE_ACCOUNT" \
      --container-name "$AZURE_CONTAINER" \
      --table-formats ICEBERG \
      --metadata-column-naming-scheme PORTABLE \
      --error-handling LOG \
      --log-target "$DLQ" \
      --retention-ms 604800000 \
      -o json)")"
  else
    local formatos
    formatos="$(formatos_de "$json")"
    if [[ -n "$formatos" && "$formatos" != *ICEBERG* ]]; then
      echo "Tableflow ya está en $TOPIC con formato $formatos. Un tópico admite un solo formato." >&2
      exit 1
    fi
    echo "Tableflow ya está habilitado en $TOPIC."
  fi

  local path=""
  [[ -n "$json" ]] && path="$(ruta_de "$json")"
  if [[ -z "$path" ]]; then
    json="$(tableflow_json)"
    [[ -n "$json" ]] && path="$(ruta_de "$json")"
  fi

  echo
  if [[ -z "$path" ]]; then
    echo "Tableflow quedó habilitado en $TOPIC. La ruta todavía no está."
    echo "El primer commit de un tópico corto es del orden de 5 minutos. Cuando el describe la imprima, vuelve a correr:"
    echo "  $ROOT/desplegar.sh --cerrar"
    echo "Datagen sigue publicando hasta ese momento."
    guardar
    return 0
  fi

  echo "Table location:"
  echo "  $path"
  if [[ "$DATAGEN_PAUSADO" == "1" ]]; then
    echo "Datagen ya estaba en pausa."
  else
    echo "La ruta ya está. Espera 1 minuto y pausa Datagen."
    sleep 60
    if confluent connect cluster pause "$CONNECTOR_ID" --cluster "$CLUSTER" --environment "$ENV"; then
      DATAGEN_PAUSADO=1
      echo "Conector $CONNECTOR_ID en pausa."
    else
      echo "No pude pausarlo. Si no está en pausa: $ROOT/desplegar.sh --pausar" >&2
    fi
  fi
  guardar
  echo
  echo "Siguiente: el catálogo REST de Tableflow y el lector de ADLS."
  echo "  $ROOT/../azure/desplegar.sh --lector"
  echo "  $ROOT/desplegar.sh --catalogo"
  echo "  $ROOT/../motores/desplegar.sh"
}

conector_o_salir() {
  cargar
  sesion
  if [[ -z "$CONNECTOR_ID" ]]; then
    CONNECTOR_ID="$(buscar_conector || true)"
  fi
  if [[ -z "$CONNECTOR_ID" ]]; then
    echo "No hay conector $CONNECTOR_NAME." >&2
    exit 1
  fi
}

pausar() {
  conector_o_salir
  confluent connect cluster pause "$CONNECTOR_ID" --cluster "$CLUSTER" --environment "$ENV"
  DATAGEN_PAUSADO=1
  guardar
  echo "Conector $CONNECTOR_ID en pausa."
}

reanudar() {
  conector_o_salir
  confluent connect cluster resume "$CONNECTOR_ID" --cluster "$CLUSTER" --environment "$ENV"
  DATAGEN_PAUSADO=0
  guardar
  echo "Conector $CONNECTOR_ID en marcha."
}

org_id() {
  local json
  json="$(solo_json "$(confluent organization list -o json 2>/dev/null || true)")"
  [[ -n "$json" ]] || return 0
  printf '%s' "$json" | jq -r '
    (if type == "array" then . elif .data then .data else [.] end)
    | .[0].id // .[0].resource_id // empty'
}

catalogo() {
  sesion
  cargar
  local org uri json
  org="$(org_id || true)"
  if [[ -z "$org" ]]; then
    echo "No pude leer la organización con confluent organization list." >&2
    echo "Copia la URI de la página Tableflow, Cluster API access, a TABLEFLOW_REST_URI en $CATALOGO_ENV." >&2
    exit 1
  fi
  uri="https://tableflow.${REGION}.${CLOUD}.confluent.cloud/iceberg/catalog/organizations/${org}/environments/${ENV}"
  if [[ -z "$TABLEFLOW_API_KEY" || -z "$TABLEFLOW_API_SECRET" ]]; then
    echo "Creando la API key de Tableflow..."
    json="$(solo_json "$(confluent api-key create --resource tableflow --description tableflow-iceberg-demo -o json)")"
    TABLEFLOW_API_KEY="$(campo "$json" '.key // .api_key // empty')"
    TABLEFLOW_API_SECRET="$(campo "$json" '.secret // .api_secret // empty')"
  fi
  if [[ -z "$TABLEFLOW_API_KEY" || -z "$TABLEFLOW_API_SECRET" ]]; then
    echo "No pude leer la API key de Tableflow." >&2
    exit 1
  fi
  TABLEFLOW_REST_URI="$uri"
  guardar
  umask 077
  {
    printf 'TABLEFLOW_REST_URI=%s\n' "$TABLEFLOW_REST_URI"
    printf 'TABLEFLOW_API_KEY=%s\n' "$TABLEFLOW_API_KEY"
    printf 'TABLEFLOW_API_SECRET=%s\n' "$TABLEFLOW_API_SECRET"
    printf 'KAFKA_CLUSTER_ID=%s\n' "$CLUSTER"
    printf 'KAFKA_TOPIC=%s\n' "$TOPIC"
  } >"$CATALOGO_ENV"
  chmod 600 "$CATALOGO_ENV"
  echo "URI del catálogo REST:"
  echo "  $TABLEFLOW_REST_URI"
  echo "Confírmala en Confluent Cloud, Tableflow, Cluster API access. Si el host no coincide, edita TABLEFLOW_REST_URI en $CATALOGO_ENV."
  echo "La API key de Tableflow es $TABLEFLOW_API_KEY. El secret quedó en ese archivo y no se imprime."
  echo
  echo "Siguiente, cuando el lector ya exista:"
  echo "  $ROOT/../motores/desplegar.sh"
}

cargar
case "$ACCION" in
  abrir) abrir ;;
  cerrar) cerrar ;;
  pausar) pausar ;;
  reanudar) reanudar ;;
  catalogo) catalogo ;;
esac
