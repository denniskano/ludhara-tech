#!/usr/bin/env bash
# Configura la POC Iceberg/Polaris en el cluster Basic lkc-2ryr1m.
# No llama a los scripts de la POC Delta y no habilita DELTA.
#
# Antes, corre ../azure/desplegar.sh.
#
#   ./desplegar.sh
#       Crea la provider integration tableflow-polaris-demo, le pone el
#       tenant e imprime el Application ID:
#         ../azure/desplegar.sh --app-id <application-id>
#
#   ./desplegar.sh --cerrar
#       Tópico, Datagen TRANSACTIONS y Tableflow en Iceberg.
#       Cuando aparece el table location, espera 1 minuto y pausa Datagen.
#       No publica el catálogo.
#
#   ./desplegar.sh --reanudar
#   ./desplegar.sh --pausar
#
#   ./desplegar.sh --polaris
#       Publica la metadata en Apache Polaris. Lee ../polaris.env.
#       El tópico Iceberg ya tiene que tener table location.
#       El CLI llama a esta integration "snowflake": es el contrato de
#       Snowflake Open Catalog, que es el de Polaris.
set -euo pipefail

ENV="${CONFLUENT_ENV_ID:-env-3r253o}"
CLUSTER="${KAFKA_CLUSTER_ID:-lkc-2ryr1m}"
TOPIC="${KAFKA_TOPIC:-rdv-polaris-transactions}"
DLQ="${TABLEFLOW_DLQ:-rdv-polaris-tableflow-dlq}"
INTEGRATION_NAME="${PROVIDER_INTEGRATION_NAME:-tableflow-polaris-demo}"
CONNECTOR_NAME="${CONNECTOR_NAME:-datagen-polaris-demo}"
CATALOG_INTEGRATION_NAME="${CATALOG_INTEGRATION_NAME:-tableflow-polaris}"

ROOT="$(cd "$(dirname "$0")" && pwd)"
SALIDAS="$ROOT/salidas.env"
AZURE_SALIDAS="$ROOT/../azure/salidas.env"
POLARIS_ENV="$ROOT/../polaris.env"
DATAGEN_JSON="$ROOT/datagen.json"

MODO="abrir"
INTEGRATION_ID_ARG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --cerrar) MODO="cerrar"; shift ;;
    --pausar) MODO="pausar"; shift ;;
    --reanudar) MODO="reanudar"; shift ;;
    --polaris) MODO="polaris"; shift ;;
    --integration-id)
      INTEGRATION_ID_ARG="${2:-}"
      shift 2
      ;;
    *)
      echo "Uso: $0 [--cerrar | --pausar | --reanudar | --polaris] [--integration-id <cspi-...>]" >&2
      exit 1
      ;;
  esac
done

if [[ "$TOPIC" == "rdv-demo-transactions" || "$INTEGRATION_NAME" == "tableflow-rdv-demo" || "$CATALOG_INTEGRATION_NAME" == "tableflow-rdv-uc" ]]; then
  echo "Esos nombres son de la POC Delta." >&2
  exit 1
fi

for cmd in confluent jq; do
  command -v "$cmd" >/dev/null || { echo "Falta $cmd." >&2; exit 1; }
done

sesion_vigente() {
  confluent kafka cluster describe "$CLUSTER" --environment "$ENV" -o json >/dev/null 2>&1
}

if ! sesion_vigente; then
  echo
  echo "La sesión de Confluent caducó. Abre tú el enlace que imprime el CLI; el navegador no se abre solo."
  echo "Cuando la página termine, pega aquí el código que te pida."
  echo
  confluent login --no-browser
  if ! sesion_vigente; then
    echo "Sigo sin poder leer el cluster $CLUSTER en el environment $ENV." >&2
    exit 1
  fi
fi

PROVIDER_INTEGRATION_ID=""
CONFLUENT_APP_ID=""
KAFKA_API_KEY=""
KAFKA_API_SECRET=""
CONNECTOR_ID=""
CATALOG_INTEGRATION_ID=""
DATAGEN_PAUSADO=0

if [[ -f "$SALIDAS" ]]; then
  # shellcheck disable=SC1090
  source "$SALIDAS"
fi
[[ -n "$INTEGRATION_ID_ARG" ]] && PROVIDER_INTEGRATION_ID="$INTEGRATION_ID_ARG"

guardar() {
  umask 077
  {
    printf 'CONFLUENT_ENV_ID=%s\n' "$ENV"
    printf 'KAFKA_CLUSTER_ID=%s\n' "$CLUSTER"
    printf 'KAFKA_TOPIC=%s\n' "$TOPIC"
    printf 'PROVIDER_INTEGRATION_NAME=%s\n' "$INTEGRATION_NAME"
    printf 'PROVIDER_INTEGRATION_ID=%s\n' "$PROVIDER_INTEGRATION_ID"
    printf 'CONFLUENT_APP_ID=%s\n' "$CONFLUENT_APP_ID"
    printf 'KAFKA_API_KEY=%s\n' "$KAFKA_API_KEY"
    printf 'KAFKA_API_SECRET=%s\n' "$KAFKA_API_SECRET"
    printf 'CONNECTOR_NAME=%s\n' "$CONNECTOR_NAME"
    printf 'CONNECTOR_ID=%s\n' "$CONNECTOR_ID"
    printf 'CATALOG_INTEGRATION_NAME=%s\n' "$CATALOG_INTEGRATION_NAME"
    printf 'CATALOG_INTEGRATION_ID=%s\n' "$CATALOG_INTEGRATION_ID"
    printf 'DATAGEN_PAUSADO=%s\n' "$DATAGEN_PAUSADO"
  } >"$SALIDAS"
  chmod 600 "$SALIDAS"
}

solo_json() {
  printf '%s\n' "$1" | sed -n '/^[\[{]/,$p'
}

leer_azure() {
  if [[ ! -f "$AZURE_SALIDAS" ]]; then
    echo "No está $AZURE_SALIDAS. Primero corre $ROOT/../azure/desplegar.sh." >&2
    exit 1
  fi
  # shellcheck disable=SC1090
  source "$AZURE_SALIDAS"
  : "${AZURE_TENANT_ID:?}"
  : "${AZURE_STORAGE_ACCOUNT:?}"
  : "${AZURE_CONTAINER:?}"
  if [[ "${AZURE_CONTAINER}" != "rdv-polaris" || "${AZURE_RESOURCE_GROUP:-}" != "rg-tableflow-polaris-demo" ]]; then
    echo "azure/salidas.env no es el de esta POC (container ${AZURE_CONTAINER}, grupo ${AZURE_RESOURCE_GROUP:-})." >&2
    exit 1
  fi
}

campo() {
  local json="$1" filtro="$2"
  printf '%s' "$json" | jq -r "$filtro"
}

app_id_de() {
  campo "$1" '.config.confluent_multi_tenant_app_id // .confluent_multi_tenant_app_id // empty'
}

estado_de() {
  campo "$1" 'if (.status | type) == "string" then .status elif (.status | type) == "object" then (.status.phase // .status.status // empty) else empty end'
}

sin_secretos() {
  printf '%s\n' "$1" | jq 'del(.client_secret, .spec.client_secret, .config.client_secret)' 2>/dev/null || true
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

describe_integracion() {
  local raw
  raw="$(confluent provider-integration v2 describe "$PROVIDER_INTEGRATION_ID" --environment "$ENV" -o json)"
  solo_json "$raw"
}

abrir() {
  leer_azure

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

  CONFLUENT_APP_ID="$(app_id_de "$json")"
  guardar
  if [[ -z "$CONFLUENT_APP_ID" ]]; then
    echo "La integración $PROVIDER_INTEGRATION_ID no trajo el Application ID." >&2
    echo "$json" >&2
    exit 1
  fi

  echo
  echo "Pega este Application ID en Azure. Crea el service principal y los dos roles sobre la cuenta de esta POC:"
  echo "  $ROOT/../azure/desplegar.sh --app-id $CONFLUENT_APP_ID"
  echo
  echo "Estado de la integración: ${estado:-desconocido}."
  echo "Espera unos 3 minutos a que los roles propaguen y sigue con:"
  echo "  $ROOT/desplegar.sh --cerrar"
  echo
  echo "Copia local: $SALIDAS"
}

asegurar_kafka_key() {
  if [[ -n "$KAFKA_API_KEY" && -n "$KAFKA_API_SECRET" ]]; then
    return
  fi
  echo "Creando una API key de Kafka para Datagen..."
  local json
  json="$(solo_json "$(confluent api-key create --resource "$CLUSTER" --description "$CONNECTOR_NAME" --environment "$ENV" -o json)")"
  KAFKA_API_KEY="$(campo "$json" '.api_key // .key // empty')"
  KAFKA_API_SECRET="$(campo "$json" '.api_secret // .secret // empty')"
  if [[ -z "$KAFKA_API_KEY" || -z "$KAFKA_API_SECRET" ]]; then
    echo "La API key de Kafka no salió en JSON." >&2
    exit 1
  fi
  guardar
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
  local raw
  raw="$(confluent tableflow topic describe "$TOPIC" --cluster "$CLUSTER" --environment "$ENV" -o json 2>/dev/null || true)"
  solo_json "$raw"
}

ruta_de() {
  campo "$1" '.spec.storage.table_path // .storage.table_path // .table_path // empty'
}

formatos_de() {
  campo "$1" '
    (.spec.table_formats // .table_formats // .spec.config.table_formats // empty)
    | if type == "array" then join(",") else tostring end'
}

cerrar() {
  leer_azure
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
      echo "Tableflow ya está en $TOPIC con formato $formatos. Un tópico admite un solo formato y esta POC no lo cambia." >&2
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
  echo "El catálogo no se publica en este paso. Cuando Polaris ya conozca el container, copia polaris.env.ejemplo a polaris.env y corre:"
  echo "  $ROOT/desplegar.sh --polaris"
  echo "Sin un tópico Iceberg materializado el sync se queda en pending."
  echo
  echo "Copia local: $SALIDAS"
}

buscar_catalogo() {
  local json
  json="$(confluent tableflow catalog-integration list --cluster "$CLUSTER" --environment "$ENV" -o json 2>/dev/null || true)"
  json="$(solo_json "$json")"
  [[ -n "$json" ]] || return 0
  printf '%s' "$json" | jq -r --arg n "$CATALOG_INTEGRATION_NAME" '
    (if type == "array" then . elif .data then .data else [] end)
    | map(select((.name // .display_name // .spec.name // .spec.display_name // "") == $n))
    | .[0].id // .[0].spec.id // empty'
}

publicar_polaris() {
  if [[ ! -f "$POLARIS_ENV" ]]; then
    echo "No está $POLARIS_ENV. Copia polaris.env.ejemplo y rellena el endpoint, el warehouse, el client id, el secret y el scope." >&2
    exit 1
  fi
  # shellcheck disable=SC1090
  source "$POLARIS_ENV"
  : "${POLARIS_ENDPOINT:?}"
  : "${POLARIS_WAREHOUSE:?}"
  : "${POLARIS_CLIENT_ID:?}"
  : "${POLARIS_CLIENT_SECRET:?}"
  : "${POLARIS_ALLOWED_SCOPE:?}"

  if [[ "$POLARIS_ENDPOINT" != https://* || "$POLARIS_ENDPOINT" == "https://" ]]; then
    echo "POLARIS_ENDPOINT tiene que ser la URL https del catálogo." >&2
    exit 1
  fi
  if [[ "$POLARIS_ALLOWED_SCOPE" != PRINCIPAL_ROLE:* || "$POLARIS_ALLOWED_SCOPE" == "PRINCIPAL_ROLE:" ]]; then
    echo "POLARIS_ALLOWED_SCOPE tiene que ser PRINCIPAL_ROLE:<rol>." >&2
    exit 1
  fi

  local json path
  json="$(tableflow_json)"
  if [[ -z "$json" ]]; then
    echo "Tableflow no está habilitado en $TOPIC. Primero: $ROOT/desplegar.sh --cerrar" >&2
    exit 1
  fi
  path="$(ruta_de "$json")"
  if [[ -z "$path" ]]; then
    echo "El tópico todavía no tiene table location. El sync de Polaris se quedaría en pending." >&2
    echo "Vuelve a correr --cerrar cuando el describe imprima la ruta, y después --polaris." >&2
    exit 1
  fi

  local id
  id="$(buscar_catalogo || true)"
  if [[ -n "$id" ]]; then
    CATALOG_INTEGRATION_ID="$id"
    guardar
    echo "La catalog integration ya existe: $CATALOG_INTEGRATION_ID"
    echo "Un cluster admite una integration de este tipo. Si falló, bórrala con desaprovisionar.sh y vuelve a crearla."
    return 0
  fi

  echo "Publicando en Polaris como $CATALOG_INTEGRATION_NAME (tipo snowflake en el CLI)..."
  json="$(solo_json "$(confluent tableflow catalog-integration create "$CATALOG_INTEGRATION_NAME" \
    --type snowflake \
    --endpoint "$POLARIS_ENDPOINT" \
    --warehouse "$POLARIS_WAREHOUSE" \
    --allowed-scope "$POLARIS_ALLOWED_SCOPE" \
    --client-id "$POLARIS_CLIENT_ID" \
    --client-secret "$POLARIS_CLIENT_SECRET" \
    --cluster "$CLUSTER" --environment "$ENV" -o json)")"
  CATALOG_INTEGRATION_ID="$(campo "$json" '.id // .spec.id // empty')"
  guardar
  if [[ -z "$CATALOG_INTEGRATION_ID" ]]; then
    echo "El CLI no devolvió el id de la catalog integration." >&2
    sin_secretos "$json" >&2
    exit 1
  fi
  echo "Catalog integration $CATALOG_INTEGRATION_ID."
  echo "En Polaris la tabla queda bajo el schema $CLUSTER, de solo lectura."
  echo "El nombre de la tabla es el del tópico, $TOPIC."
  echo "Databricks lee la metadata en Polaris y los archivos con sus propias credenciales al container. Polaris no entrega las del lake."
}

pausar() {
  if [[ -z "$CONNECTOR_ID" ]]; then
    CONNECTOR_ID="$(buscar_conector || true)"
  fi
  if [[ -z "$CONNECTOR_ID" ]]; then
    echo "No encontré el conector $CONNECTOR_NAME." >&2
    exit 1
  fi
  confluent connect cluster pause "$CONNECTOR_ID" --cluster "$CLUSTER" --environment "$ENV"
  DATAGEN_PAUSADO=1
  guardar
  echo "Conector $CONNECTOR_ID en pausa."
}

reanudar() {
  if [[ -z "$CONNECTOR_ID" ]]; then
    CONNECTOR_ID="$(buscar_conector || true)"
  fi
  if [[ -z "$CONNECTOR_ID" ]]; then
    echo "No encontré el conector $CONNECTOR_NAME." >&2
    exit 1
  fi
  confluent connect cluster resume "$CONNECTOR_ID" --cluster "$CLUSTER" --environment "$ENV"
  DATAGEN_PAUSADO=0
  guardar
  echo "Conector $CONNECTOR_ID en marcha."
  echo "Cuando haya unas decenas de mensajes:"
  echo "  $ROOT/desplegar.sh --pausar"
}

case "$MODO" in
  abrir) abrir ;;
  cerrar) cerrar ;;
  pausar) pausar ;;
  reanudar) reanudar ;;
  polaris) publicar_polaris ;;
esac
