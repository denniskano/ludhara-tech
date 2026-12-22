# Connectivity Rule en Windows (Git Bash)

Pasos para aprobar el Private Endpoint de desarrollo desde Temporal Cloud. El endpoint ya está creado y en **Pending**.

| Dato | Valor |
|---|---|
| Private Endpoint | `AZURE_EU2_DESA_PRVTEDPNT1_TMPC01_AZ1` |
| Resource group | `RSGREU2PEVED01` |
| Resource ID | `/subscriptions/5666275e-b163-4b30-a831-76ec556e59ba/resourceGroups/RSGREU2PEVED01/providers/Microsoft.Network/privateEndpoints/AZURE_EU2_DESA_PRVTEDPNT1_TMPC01_AZ1` |
| Región de la regla | `azure-centralus` |
| Cuenta Temporal | `1cf17` |

`tcld` no sirve para Azure. Hay que usar `temporal` y la extensión `temporal-cloud`. La regla tiene que crearse dentro de las 24 horas de creado el endpoint.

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

Si los zip quedaron en Descargas:

```bash
mkdir -p "$HOME/temporal-cli"
cd "$HOME/temporal-cli"
unzip "$HOME/Downloads/temporal_cli_"*.zip
unzip "$HOME/Downloads/temporal_cloud_cli_0.4.0_windows_amd64.zip"
```

Si el zip del CLI tiene otro nombre, usar el nombre real del archivo. Si `unzip` no está, descomprimir con el Explorador y copiar los dos `.exe` a `temporal-cli`.

Los dos `.exe` tienen que quedar sueltos en la raíz de `temporal-cli`, no dentro de otra subcarpeta:

```text
C:\Users\<usuario>\temporal-cli\temporal.exe
C:\Users\<usuario>\temporal-cli\temporal-cloud.exe
```

En Git Bash esa carpeta es `$HOME/temporal-cli`. Si al descomprimir aparece una carpeta intermedia, sacar los `.exe` y dejarlos ahí.

Si `unzip` dice que no encuentra `temporal.zip`, la descarga no se hizo. Volver al paso 2.

```bash
export PATH="$HOME/temporal-cli:$PATH"
temporal --version
temporal cloud --help
```

Ese `export` vale solo para la sesión abierta de Git Bash.

## 4. Iniciar sesión

La cuenta de Temporal tiene que poder crear Connectivity Rules.

```bash
temporal cloud login
```

Se abre el navegador. Entrar con la cuenta de Temporal Cloud y aceptar. Si el navegador no abre:

```bash
temporal cloud login --disable-pop-up
```

Copiar la URL que imprime, abrirla en el navegador y terminar el login.

```bash
temporal cloud whoami
```

Tiene que mostrar la cuenta `1cf17`.

Si el login dice `Login successful!` y `whoami` falla con `missing selected ALPN property`, la sesión sí quedó guardada. El fallo es la conexión gRPC hacia `saas-api.tmprl.cloud`: gRPC exige HTTP/2 y en esa conexión no se negoció ALPN `h2`. En un PC corporativo eso suele ser el proxy o la inspección TLS. No hace falta volver a hacer login.

`whoami` es solo la prueba. `temporal cloud connectivity private create` usa el mismo camino. Si `whoami` falla, la Connectivity Rule por CLI también va a fallar. El login sí puede funcionar porque lo hace el navegador.

```bash
echo "HTTPS_PROXY=$HTTPS_PROXY"
echo "HTTP_PROXY=$HTTP_PROXY"
echo "https_proxy=$https_proxy"
temporal --version
netsh winhttp show proxy
```

`temporal version 1.11.0` indica que el CLI está bien. Si `HTTPS_PROXY`, `HTTP_PROXY` y `https_proxy` salen vacíos, Git Bash está saliendo directo. Eso no descarta un proxy de Windows: muchas redes corporativas interceptan el tráfico sin definir esas variables.

`HTTPS_PROXY` no se inventa. Sale del proxy que ya usa el PC:

1. El resultado de `netsh winhttp show proxy`. Si dice `Direct access`, WinHTTP no tiene proxy.
2. En Windows: **Configuración → Red e Internet → Proxy**. Ahí aparece el proxy manual (`host:puerto`) o la dirección del script de configuración automática.
3. Si hay script, abrirlo y buscar el proxy que aplica a `saas-api.tmprl.cloud`.
4. Si no aparece ninguno, pedirlo al equipo de redes. El valor es el mismo proxy que usa el navegador para salir a internet.

En este PC, `netsh winhttp show proxy` devolvió:

```text
Servidores proxy:  163.116.128.80:8080
Lista de omisión:  *.credito.bcp.com.pe;*.bcp.com.pe;bcpcmgw.cloudapp.net;outlook.office365.com;<local>
```

`saas-api.tmprl.cloud` no está en la lista de omisión, así que Temporal tiene que salir por ese proxy. En la misma Git Bash:

```bash
export HTTPS_PROXY="http://163.116.128.80:8080"
export HTTP_PROXY="http://163.116.128.80:8080"
temporal cloud whoami
```

Si `whoami` muestra la cuenta `1cf17`, crear la Connectivity Rule en esa misma sesión.

Si el proxy pide usuario y clave, `whoami` falla con un error de autenticación del proxy. El valor queda así, sin pegar la clave en un chat ni en este archivo:

```bash
export HTTPS_PROXY="http://<usuario>:<clave>@163.116.128.80:8080"
export HTTP_PROXY="http://<usuario>:<clave>@163.116.128.80:8080"
```

Si sigue fallando, esa red no deja pasar gRPC hacia Temporal. La regla se puede crear por la API HTTPS, que no usa gRPC. Hace falta una API key de Cloud Ops con permiso para crear Connectivity Rules. Esa key no es el login del navegador.

```bash
curl --ssl-no-revoke -X POST "https://saas-api.tmprl.cloud/cloud/connectivity-rules" \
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

Si no hay API key, el comando de `temporal cloud connectivity private create` hay que correrlo desde una red que permita HTTP/2 hacia `saas-api.tmprl.cloud:443`.

## 5. Crear la Connectivity Rule

```bash
temporal cloud connectivity private create \
  --azure-pe-resource-id "/subscriptions/5666275e-b163-4b30-a831-76ec556e59ba/resourceGroups/RSGREU2PEVED01/providers/Microsoft.Network/privateEndpoints/AZURE_EU2_DESA_PRVTEDPNT1_TMPC01_AZ1" \
  --region azure-centralus
```

`--region` es la región del namespace y del alias, no la del Private Endpoint. El endpoint está en East US 2.

Guardar el `connectivityRuleId` que devuelva.

## 6. Confirmar

```bash
temporal cloud connectivity list
```

En Azure, el Private Endpoint tiene que pasar de **Pending** a **Approved**. Si sigue Pending, el resource ID no coincide o el alias no es el de centralus.

Esto aprueba el endpoint. Todavía no cierra el namespace: el attach se hace cuando DNS confirme que el hostname resuelve a la IP del endpoint.
