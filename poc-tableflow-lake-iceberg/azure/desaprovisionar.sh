#!/usr/bin/env bash
# Borra el resource group de esta POC, el service principal de Confluent
# si no es el de otra POC, y la aplicación lectora que creó --lector.
# No borra Polaris, ni rg-tableflow-rdv-demo, ni rg-tableflow-polaris-demo.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
SALIDAS="$ROOT/salidas.env"
LECTOR_ENV="$ROOT/../motores/lector.env"

SUBSCRIPTION_ID="${AZURE_SUBSCRIPTION_ID:-b4f55447-636d-4d6a-bdb8-ed32bbc32d14}"
RG="${AZURE_RESOURCE_GROUP:-rg-tableflow-iceberg-demo}"
APP_ID="${CONFLUENT_APP_ID:-}"
LECTOR_APP_ID="${LECTOR_APP_ID:-}"

if [[ -f "$SALIDAS" ]]; then
  # shellcheck disable=SC1090
  source "$SALIDAS"
  SUBSCRIPTION_ID="${AZURE_SUBSCRIPTION_ID:-$SUBSCRIPTION_ID}"
  RG="${AZURE_RESOURCE_GROUP:-$RG}"
  APP_ID="${CONFLUENT_APP_ID:-$APP_ID}"
  LECTOR_APP_ID="${LECTOR_APP_ID:-$LECTOR_APP_ID}"
fi

if [[ "$RG" != "rg-tableflow-iceberg-demo" ]]; then
  echo "Este script solo borra rg-tableflow-iceberg-demo. Encontré: $RG" >&2
  exit 1
fi

az account set --subscription "$SUBSCRIPTION_ID"
echo "Suscripción: $SUBSCRIPTION_ID"
echo "Resource group a borrar: $RG"

if az group exists --name "$RG" -o tsv | grep -qx true; then
  echo "Borrando $RG. Tarda varios minutos..."
  az group delete --name "$RG" --yes --output none
  echo "Resource group $RG borrado."
else
  echo "El resource group $RG no existe."
fi

es_de_otra_poc() {
  local app_id="$1" f
  for f in \
    "$ROOT/../../poc-tableflow-lake/azure/salidas.env" \
    "$ROOT/../../poc-tableflow-lake/confluent/salidas.env" \
    "$ROOT/../../poc-tableflow-lake-polaris/azure/salidas.env" \
    "$ROOT/../../poc-tableflow-lake-polaris/confluent/salidas.env"
  do
    if [[ -f "$f" ]] && grep -q "^CONFLUENT_APP_ID=${app_id}$" "$f"; then
      return 0
    fi
  done
  return 1
}

if [[ -n "$APP_ID" ]] && es_de_otra_poc "$APP_ID"; then
  echo "El Application ID de Confluent también está en otra POC. No lo quito del tenant."
elif [[ -n "$APP_ID" ]] && az ad sp show --id "$APP_ID" >/dev/null 2>&1; then
  az ad sp delete --id "$APP_ID"
  echo "Service principal de Confluent eliminado del tenant."
fi

if [[ -z "$LECTOR_APP_ID" ]]; then
  LECTOR_APP_ID="$(az ad app list --filter "displayName eq 'tableflow-iceberg-lector'" --query '[0].appId' -o tsv)"
fi
if [[ -n "$LECTOR_APP_ID" && "$LECTOR_APP_ID" == "$APP_ID" ]]; then
  echo "El id lector coincide con el de Confluent. No borro esa aplicación." >&2
  exit 1
fi
if [[ -n "$LECTOR_APP_ID" ]]; then
  if az ad sp show --id "$LECTOR_APP_ID" >/dev/null 2>&1; then
    az ad sp delete --id "$LECTOR_APP_ID"
  fi
  if az ad app show --id "$LECTOR_APP_ID" >/dev/null 2>&1; then
    az ad app delete --id "$LECTOR_APP_ID"
  fi
  echo "Aplicación lectora $LECTOR_APP_ID eliminada."
fi

rm -f "$SALIDAS" "$LECTOR_ENV"
echo "Listo. Confluent y los motores se apagan con sus propios scripts."
