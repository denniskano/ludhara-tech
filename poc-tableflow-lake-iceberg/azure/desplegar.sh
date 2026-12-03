#!/usr/bin/env bash
# Crea el ADLS Gen2 de la POC Iceberg en la suscripción personal
# sub-denniskano, región eastus2 (la del cluster Basic lkc-2ryr1m).
# No toca el storage de la POC Delta ni el de la POC Polaris.
#
#   ./desplegar.sh
#       Crea el resource group, la cuenta y el container vacío rdv-iceberg.
#
#   ./desplegar.sh --app-id <application-id>
#       Crea en este tenant el service principal de la provider integration
#       y le asigna Reader y Storage Blob Data Contributor.
#
#   ./desplegar.sh --lector
#       Crea una aplicación propia, solo con Storage Blob Data Reader,
#       para que Spark y Trino lean el container. El secret queda en
#       ../motores/lector.env y no se imprime.
set -euo pipefail

SUBSCRIPTION_ID="${AZURE_SUBSCRIPTION_ID:-b4f55447-636d-4d6a-bdb8-ed32bbc32d14}"
TENANT_ID="${AZURE_TENANT_ID:-307f28c3-e152-49cf-9f55-bf842a1aa587}"
LOCATION="${AZURE_LOCATION:-eastus2}"
RG="${AZURE_RESOURCE_GROUP:-rg-tableflow-iceberg-demo}"
CONTAINER="${AZURE_CONTAINER:-rdv-iceberg}"
ACCOUNT="${AZURE_STORAGE_ACCOUNT:-sttfice$(echo "$SUBSCRIPTION_ID" | tr -d '-' | cut -c1-8)}"
LECTOR_NAME="${LECTOR_APP_NAME:-tableflow-iceberg-lector}"

APP_ID="${CONFLUENT_APP_ID:-}"
LECTOR=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --app-id)
      APP_ID="${2:-}"
      shift 2
      ;;
    --lector)
      LECTOR=1
      shift
      ;;
    *)
      echo "Uso: $0 [--app-id <application-id-de-confluent>] [--lector]" >&2
      exit 1
      ;;
  esac
done

if [[ "$RG" != "rg-tableflow-iceberg-demo" || "$CONTAINER" != "rdv-iceberg" \
  || "$ACCOUNT" == sttfrdv* || "$ACCOUNT" == sttfpol* ]]; then
  echo "Estos nombres son de otra POC." >&2
  echo "Resource group: $RG. Cuenta: $ACCOUNT. Container: $CONTAINER." >&2
  exit 1
fi

ROOT="$(cd "$(dirname "$0")" && pwd)"
SALIDAS="$ROOT/salidas.env"
LECTOR_ENV="$ROOT/../motores/lector.env"

az account set --subscription "$SUBSCRIPTION_ID"

echo "Suscripción: $SUBSCRIPTION_ID (sub-denniskano)"
echo "Resource group: $RG"
echo "Storage account: $ACCOUNT ($LOCATION)"
echo "Container: $CONTAINER"

az group create \
  --name "$RG" \
  --location "$LOCATION" \
  --tags purpose=tableflow-iceberg-demo \
  --output none

if az storage account show --name "$ACCOUNT" --resource-group "$RG" >/dev/null 2>&1; then
  echo "La cuenta $ACCOUNT ya existe."
else
  echo "Creando ADLS Gen2..."
  az storage account create \
    --name "$ACCOUNT" \
    --resource-group "$RG" \
    --location "$LOCATION" \
    --sku Standard_LRS \
    --kind StorageV2 \
    --hns true \
    --min-tls-version TLS1_2 \
    --allow-blob-public-access false \
    --public-network-access Enabled \
    --https-only true \
    --tags purpose=tableflow-iceberg-demo \
    --output none
fi

{
  read -r HNS
  read -r REGION
  read -r PUBLICA
} < <(az storage account show --name "$ACCOUNT" --resource-group "$RG" \
  --query '[isHnsEnabled, location, publicNetworkAccess]' -o tsv)
HNS="$(printf '%s' "$HNS" | tr '[:upper:]' '[:lower:]')"

if [[ "$HNS" != "true" ]]; then
  echo "La cuenta $ACCOUNT no tiene hierarchical namespace. Hay que borrarla y crearla de nuevo." >&2
  exit 1
fi
if [[ "$REGION" != "eastus2" ]]; then
  echo "La cuenta está en $REGION y el cluster Kafka está en eastus2." >&2
  exit 1
fi
if [[ "$PUBLICA" != "Enabled" ]]; then
  echo "El acceso público está en $PUBLICA. Un cluster Basic no puede usar private endpoints." >&2
  exit 1
fi

KEY="$(az storage account keys list --resource-group "$RG" --account-name "$ACCOUNT" --query '[0].value' -o tsv)"
az storage container create \
  --name "$CONTAINER" \
  --account-name "$ACCOUNT" \
  --account-key "$KEY" \
  --output none

EXISTENTES="$(az storage blob list --account-name "$ACCOUNT" --account-key "$KEY" --container-name "$CONTAINER" --query 'length(@)' -o tsv)"
if [[ "$EXISTENTES" != "0" && -z "$APP_ID" && "$LECTOR" == "0" ]]; then
  echo "El container $CONTAINER ya tiene $EXISTENTES objetos. Tableflow exige que esté vacío al habilitarlo." >&2
  exit 1
fi
if [[ "$EXISTENTES" != "0" ]]; then
  echo "El container ya tiene $EXISTENTES objetos. Sigo: este paso no vuelve a habilitar Tableflow."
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

asignar_acceso() {
  local app_id="$1"
  if es_de_otra_poc "$app_id"; then
    echo "Ese Application ID es de otra POC. Esta necesita el de tableflow-iceberg-demo." >&2
    exit 1
  fi

  echo "Creando el service principal de Confluent ($app_id) en el tenant..."
  if ! az ad sp show --id "$app_id" >/dev/null 2>&1; then
    if ! az ad sp create --id "$app_id" --output none; then
      echo "No se pudo crear el service principal. Si el tenant pide consentimiento, ábrelo con un administrador y vuelve a correr este comando:" >&2
      echo "  https://login.microsoftonline.com/${TENANT_ID}/adminconsent?client_id=${app_id}" >&2
      exit 1
    fi
  fi

  local sp_id storage_id rol
  sp_id="$(az ad sp show --id "$app_id" --query id -o tsv)"
  storage_id="$(az storage account show --name "$ACCOUNT" --resource-group "$RG" --query id -o tsv)"
  for rol in "Reader" "Storage Blob Data Contributor"; do
    if [[ -z "$(az role assignment list --assignee-object-id "$sp_id" --scope "$storage_id" --role "$rol" --query '[0].id' -o tsv)" ]]; then
      az role assignment create \
        --assignee-object-id "$sp_id" \
        --assignee-principal-type ServicePrincipal \
        --role "$rol" \
        --scope "$storage_id" \
        --output none
      echo "Asignado $rol."
    else
      echo "$rol ya estaba asignado."
    fi
  done
  echo "Espera unos 3 minutos y valida la provider integration en Confluent Cloud."
}

crear_lector() {
  local app_id secret sp_id storage_id previo="" secreto_previo=""
  app_id="$(az ad app list --filter "displayName eq '${LECTOR_NAME}'" --query '[0].appId' -o tsv)"
  if [[ -f "$LECTOR_ENV" ]]; then
    previo="$(sed -n 's/^LECTOR_APP_ID=//p' "$LECTOR_ENV" | head -n 1)"
    secreto_previo="$(sed -n 's/^LECTOR_CLIENT_SECRET=//p' "$LECTOR_ENV" | head -n 1)"
  fi
  if [[ -n "$app_id" && "$app_id" == "$previo" && -n "$secreto_previo" ]]; then
    secret="$secreto_previo"
    echo "Reutilizo la aplicación lectora y el secret ya guardado."
  else
    if [[ -z "$app_id" ]]; then
      echo "Creando la aplicación $LECTOR_NAME..."
      app_id="$(az ad app create --display-name "$LECTOR_NAME" --query appId -o tsv)"
    else
      echo "La aplicación $LECTOR_NAME ya existe. Renuevo el secret."
    fi
    if ! az ad sp show --id "$app_id" >/dev/null 2>&1; then
      az ad sp create --id "$app_id" --output none
    fi
    secret="$(az ad app credential reset --id "$app_id" --display-name motores --years 1 --query password -o tsv | tail -n 1)"
  fi
  if [[ -z "$secret" ]]; then
    echo "No pude obtener el secret del lector." >&2
    exit 1
  fi
  sp_id="$(az ad sp show --id "$app_id" --query id -o tsv)"
  storage_id="$(az storage account show --name "$ACCOUNT" --resource-group "$RG" --query id -o tsv)"
  if [[ -z "$(az role assignment list --assignee-object-id "$sp_id" --scope "$storage_id" --role "Storage Blob Data Reader" --query '[0].id' -o tsv)" ]]; then
    az role assignment create \
      --assignee-object-id "$sp_id" \
      --assignee-principal-type ServicePrincipal \
      --role "Storage Blob Data Reader" \
      --scope "$storage_id" \
      --output none
    echo "Asignado Storage Blob Data Reader al lector."
  else
    echo "Storage Blob Data Reader ya estaba asignado."
  fi
  umask 077
  {
    printf 'AZURE_TENANT_ID=%s\n' "$TENANT_ID"
    printf 'AZURE_STORAGE_ACCOUNT=%s\n' "$ACCOUNT"
    printf 'AZURE_CONTAINER=%s\n' "$CONTAINER"
    printf 'LECTOR_APP_ID=%s\n' "$app_id"
    printf 'LECTOR_CLIENT_SECRET=%s\n' "$secret"
  } >"$LECTOR_ENV"
  chmod 600 "$LECTOR_ENV"
  echo "El secret del lector quedó en $LECTOR_ENV. No se imprime."
  echo "El rol puede tardar unos minutos en propagarse."
  LECTOR_APP_ID="$app_id"
}

LECTOR_APP_ID=""
if [[ -f "$SALIDAS" ]]; then
  # shellcheck disable=SC1090
  source "$SALIDAS"
  LECTOR_APP_ID="${LECTOR_APP_ID:-}"
  if [[ -z "$APP_ID" ]]; then
    APP_ID="${CONFLUENT_APP_ID:-}"
  fi
fi

if [[ -n "$APP_ID" ]]; then
  asignar_acceso "$APP_ID"
fi
if [[ "$LECTOR" == "1" ]]; then
  crear_lector
fi

umask 077
cat >"$SALIDAS" <<EOF
AZURE_SUBSCRIPTION_ID=$SUBSCRIPTION_ID
AZURE_TENANT_ID=$TENANT_ID
AZURE_RESOURCE_GROUP=$RG
AZURE_STORAGE_ACCOUNT=$ACCOUNT
AZURE_CONTAINER=$CONTAINER
AZURE_LOCATION=$LOCATION
CONFLUENT_APP_ID=$APP_ID
LECTOR_APP_ID=$LECTOR_APP_ID
EOF
chmod 600 "$SALIDAS"

echo
echo "Tenant ID:        $TENANT_ID"
echo "Storage account:  $ACCOUNT"
echo "Container:        $CONTAINER"
if [[ -z "$APP_ID" && "$LECTOR" == "0" ]]; then
  echo
  echo "Siguiente paso, en Confluent Cloud:"
  echo "  $ROOT/../confluent/desplegar.sh"
  echo "Ese script imprime el Application ID de esta POC. Ciérralo aquí con:"
  echo "  $(basename "$0") --app-id <application-id>"
fi
echo
echo "Copia local: $SALIDAS"
