#!/usr/bin/env bash
# Apaga Spark y Trino de esta POC y borra las propiedades que contienen secretos.
# No borra catalogo.env ni lector.env: los otros scripts los usan para desaprovisionar.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
docker compose -f "$ROOT/compose.yml" --project-name tableflow-iceberg down
rm -f "$ROOT/trino/catalog/tableflow.properties" "$ROOT/spark/spark-defaults.conf" "$ROOT/spark.env"
echo "Spark y Trino apagados. Las propiedades con secretos se borraron."
