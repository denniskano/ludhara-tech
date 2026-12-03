#!/usr/bin/env bash
# Levanta Apache Polaris 1.9.0 en esta máquina y escribe ../polaris.env.
# No necesita la cuenta de storage para arrancar. Esa cuenta se registra
# en el catálogo al volver a correr este script, cuando ya exista
# ../azure/salidas.env.
#
# No lo publica en internet: para eso está exponer.sh.
# Confluent Cloud no puede usar http://localhost.
#
# El metastore es en memoria. Si el contenedor se reinicia, el catálogo
# y el principal se pierden y este script los vuelve a crear.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
AZURE_SALIDAS="$ROOT/../azure/salidas.env"
POLARIS_ENV="$ROOT/../polaris.env"
ROOT_ENV="$ROOT/root.env"
COMPOSE=(docker compose --env-file "$ROOT_ENV" -f "$ROOT/compose.yml" -p tableflow-polaris)

CATALOG="tableflow_polaris"
CATALOGO_LOCAL="tableflow_local"
UBICACION_LOCAL="file:///tmp/tableflow-local/"
PRINCIPAL="tableflow_writer"
ROL="tableflow_writer"
CATALOG_ROLE="tableflow_catalog"
REALM="POLARIS"
BASE="http://127.0.0.1:8181"

for cmd in docker curl jq python3; do
  command -v "$cmd" >/dev/null || { echo "Falta $cmd." >&2; exit 1; }
done
docker compose version >/dev/null

UBICACION=""
AZURE_TENANT_ID=""
if [[ -f "$AZURE_SALIDAS" ]]; then
  # shellcheck disable=SC1090
  source "$AZURE_SALIDAS"
  if [[ "${AZURE_CONTAINER:-}" != "rdv-polaris" || "${AZURE_RESOURCE_GROUP:-}" != "rg-tableflow-polaris-demo" ]]; then
    echo "azure/salidas.env no es el de esta POC." >&2
    exit 1
  fi
  : "${AZURE_STORAGE_ACCOUNT:?}"
  : "${AZURE_TENANT_ID:?}"
  UBICACION="abfss://${AZURE_CONTAINER}@${AZURE_STORAGE_ACCOUNT}.dfs.core.windows.net/"
fi

if [[ ! -f "$ROOT_ENV" ]]; then
  umask 077
  printf 'POLARIS_ROOT_SECRET=%s\n' "$(openssl rand -hex 24)" >"$ROOT_ENV"
  chmod 600 "$ROOT_ENV"
fi
# shellcheck disable=SC1090
source "$ROOT_ENV"
: "${POLARIS_ROOT_SECRET:?}"

echo "Levantando Polaris en ${BASE} (imagen apache/polaris:1.9.0)..."
"${COMPOSE[@]}" up -d --wait --wait-timeout 180

token() {
  local cuerpo
  cuerpo="$(curl -sS -X POST "${BASE}/api/catalog/v1/oauth/tokens" \
    -H 'Content-Type: application/x-www-form-urlencoded' \
    --data-urlencode 'grant_type=client_credentials' \
    --data-urlencode 'client_id=root' \
    --data-urlencode "client_secret=${POLARIS_ROOT_SECRET}" \
    --data-urlencode 'scope=PRINCIPAL_ROLE:ALL')"
  printf '%s' "$cuerpo" | jq -r '.access_token // empty'
}

TOKEN="$(token)"
if [[ -z "$TOKEN" || "$TOKEN" == "null" ]]; then
  echo "No pude obtener el token de root. Si el contenedor ya estaba creado con otro secreto, córrelo con ./desaprovisionar.sh y vuelve a empezar." >&2
  exit 1
fi

TMP="$(mktemp)"
trap 'rm -f "$TMP"' EXIT

api() {
  local method="$1" path="$2" body="${3:-}"
  local args=(-sS -o "$TMP" -w '%{http_code}' -X "$method"
    -H "Authorization: Bearer ${TOKEN}"
    -H "Polaris-Realm: ${REALM}"
    -H "Accept: application/json")
  if [[ -n "$body" ]]; then
    args+=(-H "Content-Type: application/json" -d "$body")
  fi
  curl "${args[@]}" "${BASE}/api/management/v1${path}"
}

esperar() {
  local code="$1" accion="$2"
  case "$code" in
    200|201|204|409) return 0 ;;
    *)
      echo "Falló ${accion} (HTTP ${code})." >&2
      jq 'del(.credentials)' "$TMP" >&2 2>/dev/null || cat "$TMP" >&2
      exit 1
      ;;
  esac
}

conceder() {
  local catalog="$1"
  code="$(api POST "/catalogs/${catalog}/catalog-roles" "$(jq -n --arg nombre "$CATALOG_ROLE" '{catalogRole: {name: $nombre, properties: {}}}')")"
  esperar "$code" "crear el catalog role de ${catalog}"
  code="$(api PUT "/principal-roles/${ROL}/catalog-roles/${catalog}" "$(jq -n --arg nombre "$CATALOG_ROLE" '{catalogRole: {name: $nombre}}')")"
  esperar "$code" "asignar el catalog role de ${catalog}"
  code="$(api PUT "/catalogs/${catalog}/catalog-roles/${CATALOG_ROLE}/grants" '{"type":"catalog","privilege":"CATALOG_MANAGE_CONTENT"}')"
  esperar "$code" "dar CATALOG_MANAGE_CONTENT en ${catalog}"
}

code="$(api GET "/principals/${PRINCIPAL}")"
SECRETO_NUEVO=""
if [[ "$code" == "200" ]]; then
  if [[ ! -f "$POLARIS_ENV" ]] || ! grep -q '^POLARIS_CLIENT_ID=' "$POLARIS_ENV"; then
    echo "El principal ${PRINCIPAL} ya existe y el client secret solo se entrega al crearlo." >&2
    echo "Corre ./desaprovisionar.sh y vuelve a desplegar." >&2
    exit 1
  fi
  echo "El principal ${PRINCIPAL} ya existe. Conservo el secreto de polaris.env."
elif [[ "$code" == "404" ]]; then
  echo "Creando el principal ${PRINCIPAL}..."
  code="$(api POST /principals "$(jq -n --arg nombre "$PRINCIPAL" '{principal: {name: $nombre, properties: {}}}')")"
  esperar "$code" "crear el principal"
  CLIENT_ID="$(jq -r '.credentials.clientId // empty' "$TMP")"
  CLIENT_SECRET="$(jq -r '.credentials.clientSecret // empty' "$TMP")"
  if [[ -z "$CLIENT_ID" || -z "$CLIENT_SECRET" ]]; then
    echo "Polaris no devolvió el client id y el secret del principal." >&2
    exit 1
  fi
  SECRETO_NUEVO=1
else
  esperar "$code" "leer el principal"
fi

code="$(api POST /principal-roles "$(jq -n --arg nombre "$ROL" '{principalRole: {name: $nombre, properties: {}}}')")"
esperar "$code" "crear el principal role"
code="$(api PUT "/principals/${PRINCIPAL}/principal-roles" "$(jq -n --arg nombre "$ROL" '{principalRole: {name: $nombre}}')")"
esperar "$code" "asignar el principal role"

code="$(api GET "/catalogs/${CATALOGO_LOCAL}")"
if [[ "$code" == "200" ]]; then
  echo "El catálogo local ${CATALOGO_LOCAL} ya existe."
elif [[ "$code" == "404" ]]; then
  echo "Creando el catálogo local ${CATALOGO_LOCAL} en ${UBICACION_LOCAL}..."
  code="$(api POST /catalogs "$(jq -n --arg nombre "$CATALOGO_LOCAL" --arg ubi "$UBICACION_LOCAL" '{
    catalog: {
      name: $nombre,
      type: "INTERNAL",
      properties: {"default-base-location": $ubi},
      storageConfigInfo: {
        storageType: "FILE",
        allowedLocations: [$ubi]
      }
    }
  }')")"
  esperar "$code" "crear el catálogo local"
else
  esperar "$code" "leer el catálogo local"
fi
conceder "$CATALOGO_LOCAL"

if [[ -n "$UBICACION" ]]; then
  code="$(api GET "/catalogs/${CATALOG}")"
  if [[ "$code" == "200" ]]; then
    actual="$(jq -r '.storageConfigInfo.allowedLocations[0] // empty' "$TMP")"
    if [[ "$actual" != "$UBICACION" ]]; then
      echo "El catálogo ${CATALOG} ya existe y apunta a ${actual:-otra ubicación}, no a ${UBICACION}." >&2
      exit 1
    fi
    echo "El catálogo ${CATALOG} ya apunta a ${AZURE_STORAGE_ACCOUNT}."
  elif [[ "$code" == "404" ]]; then
    echo "Registrando la cuenta ${AZURE_STORAGE_ACCOUNT} en el catálogo ${CATALOG}..."
    code="$(api POST /catalogs "$(jq -n --arg nombre "$CATALOG" --arg ubi "$UBICACION" --arg tenant "$AZURE_TENANT_ID" '{
      catalog: {
        name: $nombre,
        type: "INTERNAL",
        properties: {
          "default-base-location": $ubi,
          "polaris.config.allow.unstructured.table.location": "true"
        },
        storageConfigInfo: {
          storageType: "AZURE",
          tenantId: $tenant,
          hierarchical: true,
          allowedLocations: [$ubi]
        }
      }
    }')")"
    esperar "$code" "crear el catálogo"
  else
    esperar "$code" "leer el catálogo"
  fi

  conceder "$CATALOG"
fi

if [[ -z "${CLIENT_ID:-}" ]]; then
  # shellcheck disable=SC1090
  source "$POLARIS_ENV"
  CLIENT_ID="${POLARIS_CLIENT_ID:?}"
  CLIENT_SECRET="${POLARIS_CLIENT_SECRET:?}"
fi

ENDPOINT="${BASE}/api/catalog"
if [[ -f "$POLARIS_ENV" ]]; then
  previo="$(python3 - "$POLARIS_ENV" <<'PY'
import pathlib, sys
for line in pathlib.Path(sys.argv[1]).read_text().splitlines():
    if line.startswith("POLARIS_ENDPOINT="):
        value = line.split("=", 1)[1].strip().strip("'\"")
        print(value)
        break
PY
)"
  if [[ "$previo" == https://* ]]; then
    ENDPOINT="$previo"
  fi
fi

umask 077
python3 - "$POLARIS_ENV" "$ENDPOINT" "$CATALOG" "$CLIENT_ID" "$CLIENT_SECRET" "PRINCIPAL_ROLE:${ROL}" <<'PY'
import pathlib, sys
path, endpoint, warehouse, client_id, client_secret, scope = sys.argv[1:]

def q(value):
    return "'" + value.replace("'", "'\\''") + "'"

text = "\n".join([
    "# Lo escribió polaris/desplegar.sh. No lo copies al repo.",
    f"POLARIS_ENDPOINT={q(endpoint)}",
    f"POLARIS_WAREHOUSE={q(warehouse)}",
    f"POLARIS_CLIENT_ID={q(client_id)}",
    f"POLARIS_CLIENT_SECRET={q(client_secret)}",
    f"POLARIS_ALLOWED_SCOPE={q(scope)}",
    "",
])
pathlib.Path(path).write_text(text)
PY
chmod 600 "$POLARIS_ENV"

cuerpo="$(curl -sS -X POST "${BASE}/api/catalog/v1/oauth/tokens" \
  -H 'Content-Type: application/x-www-form-urlencoded' \
  --data-urlencode 'grant_type=client_credentials' \
  --data-urlencode "client_id=${CLIENT_ID}" \
  --data-urlencode "client_secret=${CLIENT_SECRET}" \
  --data-urlencode "scope=PRINCIPAL_ROLE:${ROL}")"
token_local="$(printf '%s' "$cuerpo" | jq -r '.access_token // empty')"
if [[ -z "$token_local" || "$token_local" == "null" ]]; then
  echo "El principal no pudo entrar al catálogo local." >&2
  printf '%s\n' "$cuerpo" | jq 'del(.access_token)' >&2 || true
  exit 1
fi
code="$(curl -sS -o "$TMP" -w '%{http_code}' -X POST \
  "${BASE}/api/catalog/v1/${CATALOGO_LOCAL}/namespaces" \
  -H "Authorization: Bearer ${token_local}" \
  -H "Polaris-Realm: ${REALM}" \
  -H "Content-Type: application/json" \
  -d '{"namespace":["prueba"],"properties":{}}')"
case "$code" in
  200|201|204|409) ;;
  *)
    echo "No pude crear el namespace de prueba en ${CATALOGO_LOCAL} (HTTP ${code})." >&2
    cat "$TMP" >&2
    exit 1
    ;;
esac

echo
echo "Polaris responde en esta máquina y no creó nada en Azure."
echo "Catálogo de prueba: ${CATALOGO_LOCAL}. Namespace: prueba."
echo "Consola: http://localhost:8080"
echo "Entra con el client id root. El secret es POLARIS_ROOT_SECRET en $ROOT_ENV."
echo "Los datos de Confluent quedaron en $POLARIS_ENV. El warehouse de la POC sigue siendo ${CATALOG}."
if [[ -z "$UBICACION" ]]; then
  echo
  echo "Puedes quedarte aquí. La cuenta de Azure solo hace falta para la demo con Tableflow."
  echo "Cuando la crees, vuelve a correr este script para registrarla en ${CATALOG}:"
  echo "  $ROOT/../azure/desplegar.sh"
  echo "  $ROOT/desplegar.sh"
fi
if [[ -n "$SECRETO_NUEVO" && -f "$ROOT/../confluent/salidas.env" ]] \
  && grep -qE '^CATALOG_INTEGRATION_ID=.+' "$ROOT/../confluent/salidas.env"; then
  echo "El principal se recreó. La catalog integration de Confluent sigue con el secreto anterior: bórrala y vuelve a correr --polaris."
fi
if [[ -n "$UBICACION" && "$ENDPOINT" != https://* ]]; then
  echo
  echo "Confluent Cloud no llega a localhost. Antes de ./confluent/desplegar.sh --polaris:"
  echo "  $ROOT/exponer.sh"
  echo "Eso cambia POLARIS_ENDPOINT por un HTTPS público. El túnel vive mientras esta máquina esté despierta."
fi
