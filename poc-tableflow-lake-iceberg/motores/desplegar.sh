#!/usr/bin/env bash
# Levanta Spark y Trino contra el Iceberg REST de Tableflow y el ADLS de esta POC.
# Los dos motores leen la misma tabla. No vende credenciales: cada uno usa
# la aplicación lectora de azure/desplegar.sh --lector.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
CATALOGO="$ROOT/catalogo.env"
LECTOR="$ROOT/lector.env"
TRINO_PROPS="$ROOT/trino/catalog/tableflow.properties"
SPARK_PROPS="$ROOT/spark/spark-defaults.conf"

for cmd in docker; do
  command -v "$cmd" >/dev/null || { echo "Falta $cmd." >&2; exit 1; }
done

if [[ ! -f "$CATALOGO" ]]; then
  echo "No está $CATALOGO. Corre ../confluent/desplegar.sh --catalogo." >&2
  exit 1
fi
if [[ ! -f "$LECTOR" ]]; then
  echo "No está $LECTOR. Corre ../azure/desplegar.sh --lector." >&2
  exit 1
fi

# shellcheck disable=SC1090
source "$CATALOGO"
# shellcheck disable=SC1090
source "$LECTOR"

for v in TABLEFLOW_REST_URI TABLEFLOW_API_KEY TABLEFLOW_API_SECRET \
  AZURE_TENANT_ID AZURE_STORAGE_ACCOUNT LECTOR_APP_ID LECTOR_CLIENT_SECRET \
  KAFKA_CLUSTER_ID KAFKA_TOPIC; do
  if [[ -z "${!v:-}" ]]; then
    echo "Falta $v en catalogo.env o lector.env." >&2
    exit 1
  fi
done

if [[ "$AZURE_STORAGE_ACCOUNT" == sttfrdv* || "$AZURE_STORAGE_ACCOUNT" == sttfpol* ]]; then
  echo "lector.env apunta a la cuenta de otra POC." >&2
  exit 1
fi

mkdir -p "$ROOT/trino/catalog" "$ROOT/spark"
umask 077
SPARK_ENV="$ROOT/spark.env"

{
  printf '%s\n' "connector.name=iceberg"
  printf '%s\n' "iceberg.catalog.type=rest"
  printf 'iceberg.rest-catalog.uri=%s\n' "$TABLEFLOW_REST_URI"
  printf '%s\n' "iceberg.rest-catalog.security=OAUTH2"
  printf 'iceberg.rest-catalog.oauth2.credential=%s:%s\n' "$TABLEFLOW_API_KEY" "$TABLEFLOW_API_SECRET"
  printf 'iceberg.rest-catalog.oauth2.server-uri=%s/v1/oauth/tokens\n' "$TABLEFLOW_REST_URI"
  printf '%s\n' "iceberg.rest-catalog.oauth2.scope=catalog"
  printf '%s\n' "iceberg.rest-catalog.vended-credentials-enabled=false"
  printf '%s\n' "iceberg.security=read_only"
  printf '%s\n' "fs.native-azure.enabled=true"
  printf '%s\n' "azure.auth-type=OAUTH"
  printf '%s\n' "azure.oauth.endpoint=https://login.microsoftonline.com"
  printf 'azure.oauth.tenant-id=%s\n' "$AZURE_TENANT_ID"
  printf 'azure.oauth.client-id=%s\n' "$LECTOR_APP_ID"
  printf 'azure.oauth.secret=%s\n' "$LECTOR_CLIENT_SECRET"
} >"$TRINO_PROPS"

{
  printf '%s\n' "spark.sql.extensions=org.apache.iceberg.spark.extensions.IcebergSparkSessionExtensions"
  printf '%s\n' "spark.sql.catalog.tf=org.apache.iceberg.spark.SparkCatalog"
  printf '%s\n' "spark.sql.catalog.tf.type=rest"
  printf 'spark.sql.catalog.tf.uri=%s\n' "$TABLEFLOW_REST_URI"
  printf 'spark.sql.catalog.tf.credential=%s:%s\n' "$TABLEFLOW_API_KEY" "$TABLEFLOW_API_SECRET"
  printf 'spark.sql.catalog.tf.oauth2-server-uri=%s/v1/oauth/tokens\n' "$TABLEFLOW_REST_URI"
  printf '%s\n' "spark.sql.catalog.tf.scope=catalog"
  printf '%s\n' "spark.sql.catalog.tf.io-impl=org.apache.iceberg.azure.adlsv2.ADLSFileIO"
} >"$SPARK_PROPS"

{
  printf 'AZURE_TENANT_ID=%s\n' "$AZURE_TENANT_ID"
  printf 'AZURE_CLIENT_ID=%s\n' "$LECTOR_APP_ID"
  printf 'AZURE_CLIENT_SECRET=%s\n' "$LECTOR_CLIENT_SECRET"
} >"$SPARK_ENV"
chmod 600 "$TRINO_PROPS" "$SPARK_PROPS" "$SPARK_ENV"

echo "Propiedades escritas. Los secretos no se imprimen."
echo "Subiendo Trino (8080) y Spark (notebook en 8888)..."
docker compose -f "$ROOT/compose.yml" --project-name tableflow-iceberg up -d

echo
echo "Trino:"
echo "  docker exec -it tableflow-iceberg-trino trino"
echo "  SELECT * FROM tableflow.\"${KAFKA_CLUSTER_ID}\".\"${KAFKA_TOPIC}\" LIMIT 10;"
echo
echo "Spark:"
echo "  docker exec -it tableflow-iceberg-spark spark-sql"
echo "  SELECT * FROM tf.\`${KAFKA_CLUSTER_ID}\`.\`${KAFKA_TOPIC}\` LIMIT 10;"
echo
echo "Las dos consultas leen la misma tabla. Las sentencias están en $ROOT/consultas.sql."
