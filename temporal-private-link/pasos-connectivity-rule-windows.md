# Connectivity Rule en Windows (Git Bash)

Pasos para aprobar el Private Endpoint de desarrollo desde Temporal Cloud. El endpoint ya está creado y en **Pending**. El Service Account y su API key ya existen. La key no se escribe en este archivo.

| Dato | Valor |
|---|---|
| Private Endpoint | `AZURE_EU2_DESA_PRVTEDPNT1_TMPC01_AZ1` |
| Resource group | `RSGREU2PEVED01` |
| Resource ID | `/subscriptions/5666275e-b163-4b30-a831-76ec556e59ba/resourceGroups/RSGREU2PEVED01/providers/Microsoft.Network/privateEndpoints/AZURE_EU2_DESA_PRVTEDPNT1_TMPC01_AZ1` |
| Región de la regla | `azure-centralus` |
| Cuenta Temporal | `1cf17` |
| Proxy de este PC | `163.116.128.80:8080` |

`tcld` no sirve para Azure. La regla se crea con la API key del Service Account. Tiene que crearse dentro de las 24 horas de creado el endpoint.

El Service Account tiene que tener rol **Global Admin**. La key hereda ese rol. Un Service Account de namespace, con rol Read, no puede crear Connectivity Rules.

## 1. Ver si ya están instalados

```bash
temporal --version
temporal cloud --help
```

Si el primero responde y el segundo muestra comandos de Cloud, pasar al paso 4.

## 2. Descargar

En esta red, `curl` de Git Bash puede fallar con `CRYPT_E_NO_REVOCATION_CHECK`. En ese caso, bajar los archivos en el navegador:

- https://temporal.download/cli/archive/latest?platform=windows&arch=amd64
- https://github.com/temporalio/cloud-cli/releases/download/v0.4.0/temporal_cloud_cli_0.4.0_windows_amd64.zip

Si `curl` sí funciona:

```bash
mkdir -p "$HOME/temporal-cli"
cd "$HOME/temporal-cli"
curl --ssl-no-revoke -L -o temporal.zip "https://temporal.download/cli/archive/latest?platform=windows&arch=amd64"
curl --ssl-no-revoke -L -o temporal-cloud.zip "https://github.com/temporalio/cloud-cli/releases/download/v0.4.0/temporal_cloud_cli_0.4.0_windows_amd64.zip"
```

`--ssl-no-revoke` solo omite la consulta de revocación. El certificado se sigue validando.

## 3. Descomprimir y ponerlos en el PATH

Los dos `.exe` tienen que quedar sueltos en la raíz de `temporal-cli`, no dentro de otra subcarpeta:

```text
C:\Users\<usuario>\temporal-cli\temporal.exe
C:\Users\<usuario>\temporal-cli\temporal-cloud.exe
```

En Git Bash esa carpeta es `$HOME/temporal-cli`. Si al descomprimir aparece una carpeta intermedia, sacar los `.exe` y dejarlos ahí.

```bash
export PATH="$HOME/temporal-cli:$PATH"
temporal --version
temporal cloud --help
```

Ese `export` vale solo para la sesión abierta de Git Bash. En este PC, `temporal version 1.11.0` ya respondió.

## 4. Proxy

`temporal cloud whoami` y `temporal cloud connectivity private create` usan gRPC hacia `saas-api.tmprl.cloud`. Si fallan con `missing selected ALPN property`, la red no está dejando pasar HTTP/2.

En este PC, `netsh winhttp show proxy` devolvió:

```text
Servidores proxy:  163.116.128.80:8080
Lista de omisión:  *.credito.bcp.com.pe;*.bcp.com.pe;bcpcmgw.cloudapp.net;outlook.office365.com;<local>
```

`saas-api.tmprl.cloud` no está en la lista de omisión. En la misma Git Bash:

```bash
export HTTPS_PROXY="http://163.116.128.80:8080"
export HTTP_PROXY="http://163.116.128.80:8080"
```

Con ese proxy, `whoami` siguió fallando con `missing selected ALPN property`. Si el comando del paso 5 falla igual, usar el `curl` del paso 6. Ese `curl` va por HTTPS y no usa gRPC.

Para ver si el proxy intercepta TLS:

```bash
curl --ssl-no-revoke -x http://163.116.128.80:8080 -vkI https://saas-api.tmprl.cloud
```

Si el `issuer` es una CA del banco o del proxy, pedir a redes que `saas-api.tmprl.cloud:443` salga sin inspección TLS.

## 5. Crear la Connectivity Rule con la API key

Reemplazar `<API_KEY>` por la key del Service Account. No pegarla en este archivo.

```bash
export PATH="$HOME/temporal-cli:$PATH"
export HTTPS_PROXY="http://163.116.128.80:8080"
export HTTP_PROXY="http://163.116.128.80:8080"

temporal cloud connectivity private create \
  --api-key "<API_KEY>" \
  --azure-pe-resource-id "/subscriptions/5666275e-b163-4b30-a831-76ec556e59ba/resourceGroups/RSGREU2PEVED01/providers/Microsoft.Network/privateEndpoints/AZURE_EU2_DESA_PRVTEDPNT1_TMPC01_AZ1" \
  --region azure-centralus
```

`--region` es la región del namespace y del alias, no la del Private Endpoint. El endpoint está en East US 2.

Guardar el `connectivityRuleId` que devuelva.

Si este comando falla con `missing selected ALPN property`, la API key no alcanza: el CLI sigue usando gRPC. Pasar al paso 6.

## 6. Si el CLI no pasa: crear la regla por HTTPS

```bash
curl --ssl-no-revoke -x http://163.116.128.80:8080 \
  -X POST "https://saas-api.tmprl.cloud/cloud/connectivity-rules" \
  -H "Authorization: Bearer <API_KEY>" \
  -H "Content-Type: application/json" \
  -d "{
    \"spec\": {
      \"privateRule\": {
        \"azurePeResourceId\": \"/subscriptions/5666275e-b163-4b30-a831-76ec556e59ba/resourceGroups/RSGREU2PEVED01/providers/Microsoft.Network/privateEndpoints/AZURE_EU2_DESA_PRVTEDPNT1_TMPC01_AZ1\",
        \"region\": \"azure-centralus\"
      }
    }
  }"
```

Guardar el id de la regla que devuelva la respuesta.

## 7. Confirmar

Si el CLI responde:

```bash
temporal cloud connectivity list --api-key "<API_KEY>"
```

En Azure, el Private Endpoint tiene que pasar de **Pending** a **Approved**. Si sigue Pending, el resource ID no coincide o el alias no es el de centralus.

Esto aprueba el endpoint. Todavía no cierra el namespace: el attach se hace cuando DNS confirme que el hostname resuelve a la IP del endpoint.
