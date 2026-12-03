#!/usr/bin/env bash
# Borra el resource group de esta POC y, si el Application ID no es el de
# la POC Delta, el service principal de Confluent en el tenant.
# No borra Polaris ni nada de rg-tableflow-rdv-demo.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
SALIDAS="$ROOT/salidas.env"

SUBSCRIPTION_ID="${AZURE_SUBSCRIPTION_ID:-b4f55447-636d-4d6a-bdb8-ed32bbc32d14}"
RG="${AZURE_RESOURCE_GROUP:-rg-tableflow-polaris-demo}"
APP_ID="${CONFLUENT_APP_ID:-}"

if [[ -f "$SALIDAS" ]]; then
  # shellcheck disable=SC1090
  source "$SALIDAS"
  SUBSCRIPTION_ID="${AZURE_SUBSCRIPTION_ID:-$SUBSCRIPTION_ID}"
  RG="${AZURE_RESOURCE_GROUP:-$RG}"
  APP_ID="${CONFLUENT_APP_ID:-$APP_ID}"
fi

if [[ "$RG" != "rg-tableflow-polaris-demo" ]]; then
  echo "Este script solo borra rg-tableflow-polaris-demo. Encontré: $RG" >&2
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

es_de_la_poc_delta() {
  local app_id="$1"
  local f
  for f in \
    "$ROOT/../../poc-tableflow-lake/azure/salidas.env" \
    "$ROOT/../../poc-tableflow-lake/confluent/salidas.env"
  do
    if [[ -f "$f" ]] && grep -q "^CONFLUENT_APP_ID=${app_id}$" "$f"; then
      return 0
    fi
  done
  return 1
}

if [[ -n "$APP_ID" ]] && es_de_la_poc_delta "$APP_ID"; then
  echo "El Application ID también está en la POC Delta. No lo quito del tenant."
elif [[ -n "$APP_ID" ]] && az ad sp show --id "$APP_ID" >/dev/null 2>&1; then
  az ad sp delete --id "$APP_ID"
  echo "Service principal $APP_ID eliminado del tenant."
fi

rm -f "$SALIDAS"
echo "Listo. Polaris, su principal y su almacén se apagan aparte."
