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

Tienen que quedar `temporal.exe` y `temporal-cloud.exe` en esa carpeta.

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
