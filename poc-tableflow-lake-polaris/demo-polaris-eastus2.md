# POC 2: Tableflow escribe Iceberg y Polaris es el catálogo

La corrida del 2 de diciembre de 2026 se desarmó el mismo día. El diagrama está en [diagramas/demo-polaris-eastus2.drawio](diagramas/demo-polaris-eastus2.drawio).

## Qué se quiso hacer

Tableflow, en el cluster Basic público `lkc-2ryr1m`, debía materializar el tópico `rdv-polaris-transactions` como Iceberg en un ADLS propio y publicar la metadata en un Apache Polaris local. Databricks se integra con ese Polaris, lee ahí el snapshot y abre los Parquet en ADLS con una credencial propia. Polaris no copia los archivos ni entrega las credenciales del lake.

```mermaid
flowchart LR
  topic["Tópico rdv-polaris-transactions"] --> tf["Tableflow Iceberg"]
  tf --> adls["ADLS rdv-polaris"]
  tf -.->|"catalog integration tipo snowflake"| polaris["Polaris"]
  polaris -.->|"metadata"| dbx["Databricks"]
  adls -->|"Parquet"| dbx
```

La flecha de Tableflow hacia Polaris no se cerró. Sin esa metadata, Databricks no llegó a consultar.

## Qué sí quedó en pie antes de borrarlo

- Polaris 1.9.0 en Docker, consola en `http://localhost:8080`, catálogo local `tableflow_local` y catálogo `tableflow_polaris` apuntando a `abfss://rdv-polaris@sttfpolb4f55447.dfs.core.windows.net/`.
- Resource group `rg-tableflow-polaris-demo`, cuenta `sttfpolb4f55447`, container `rdv-polaris`, y el service principal de la provider integration `tableflow-polaris-demo` con Reader y Storage Blob Data Contributor.
- Tópico, Datagen en pausa y Tableflow en Iceberg. El table location llegó a imprimirse.
- Túnel de Cloudflare hacia el puerto 8181. La comprobación sana era un HTTP 404 de la API de Polaris, no una página web.

## Por qué no se publicó el catálogo

`./confluent/desplegar.sh --polaris` llama a `confluent tableflow catalog-integration create --type snowflake`. La API respondió:

`400 invalid Snowflake endpoint URL: hostname must end with .snowflakecomputing.com and include account subdomain`

Esa frase no está escrita como una regla en la documentación pública. La devolvió la API. La documentación pide el mismo tipo de host por el ejemplo:

- [Integrate Tableflow with Snowflake Open Catalog](https://docs.confluent.io/cloud/current/topics/tableflow/how-to-guides/catalog-integration/integrate-with-snowflake-open-catalog-or-apache-polaris.html) pide **Snowflake Open Catalog URL:** `https://<cuenta>.snowflakecomputing.com`. Avisa que Snowflake ya no da de alta Open Catalog a cuentas nuevas. El paso a paso de esa página está escrito para Amazon S3.
- [catalog-integration create](https://docs.confluent.io/confluent-cli/current/command-reference/tableflow/catalog-integration/confluent_tableflow_catalog-integration_create.html) usa el ejemplo `https://vuser1_polaris.snowflakecomputing.com/`.
- La [referencia de la API](https://docs.confluent.io/cloud/current/ccloud/list-tableflow-v-1-catalog-integrations/) repite ese ejemplo en `endpoint` y no publica una expresión regular.

El CLI 4.83.0 no tiene otro tipo para un Polaris propio. Los tipos son `aws`, `snowflake`, `unity` y `biglake`. El storage en Azure no fue la causa de ese 400: el host del túnel no es un Open Catalog.

La cuenta personal de Snowflake, trial Enterprise en AWS São Paulo, tampoco puede producir ese host. En **Admin → Accounts → + Account** solo aparece **Create Organization Account**. Snowflake no deja crear el primer Open Catalog de una organización que nunca tuvo uno. Ni el upgrade a pago ni esa cuenta de organización activan la opción.

## Qué se borró

El cluster `lkc-2ryr1m`, el environment `env-3r253o` y la POC Delta no se tocaron.

- Confluent: conector `datagen-polaris-demo`, Tableflow del tópico, los tópicos `rdv-polaris-transactions` y `rdv-polaris-tableflow-dlq`, sus subjects, la provider integration `tableflow-polaris-demo` y la API key de Kafka. La catalog integration no llegó a existir.
- Azure: resource group `rg-tableflow-polaris-demo` y el service principal de esta POC.
- Local: contenedores de Polaris y de la consola, el túnel, `polaris.env` y `polaris/root.env`.

Segunda POC, separada de [demo-basic-eastus2.md](../poc-tableflow-lake/demo-basic-eastus2.md). Los comandos que la ejecutan están en [README.md](README.md). El cluster es el mismo Basic público de eastus2. Cambia el formato y el catálogo: Tableflow materializa **Iceberg**, y quien publica la tabla es **Apache Polaris**, no Unity Catalog.

No reutilices los scripts de la primera. Esos fuerzan Delta, escriben `azure/salidas.env` y `confluent/salidas.env`, y el alta de catálogo es `--catalogo` contra Databricks. Un tópico de Tableflow admite un solo formato. Esta POC usa otros nombres para poder convivir con la primera si las dos vuelven a desplegarse.

Polaris no entra en el Dedicated privado. La catalog integration no está soportada por red privada, y en Azure el Iceberg REST Catalog de Tableflow no tiene Private Link. El porqué está en [04-polaris.md](../poc-tableflow-lake/04-polaris.md). Esta POC es pública a propósito.

## Qué cambia respecto a la demo Delta

El lector sigue siendo Databricks. Cambia el catálogo que le dice dónde está el snapshot.

| Primera POC | Esta POC |
|---|---|
| `--table-formats DELTA` | `--table-formats ICEBERG` |
| Unity Catalog publica la tabla Delta | Polaris guarda la metadata Iceberg |
| `CREATE EXTERNAL TABLE` sobre el `_delta_log` | Lakehouse Federation: Databricks registra Polaris como catálogo Iceberg extranjero y lee la tabla en solo lectura |
| `cred_rdv_demo` y `loc_rdv_demo` | Otra credencial de Databricks sobre el container. Con BYOS, ni el IRC de Tableflow ni Polaris entregan esas credenciales |
| Tabla `dbw_tableflow_rdv_demo.rdv.transactions` | Tabla de solo lectura en Polaris, schema `lkc-2ryr1m`, nombre `rdv-polaris-transactions` |

Los Parquet los sigue escribiendo Tableflow. Polaris guarda el snapshot vigente, no una segunda copia de los archivos.

## Nombres

Mismo cluster, otros recursos.

| Pieza | Valor |
|---|---|
| Environment | `env-3r253o` |
| Cluster | `lkc-2ryr1m`, Basic, público, eastus2 |
| Suscripción | `sub-denniskano` |
| Resource group | `rg-tableflow-polaris-demo` |
| Storage account | una cuenta ADLS Gen2 nueva, HNS, acceso público habilitado, eastus2 |
| Container | `rdv-polaris`, vacío y exclusivo |
| Provider integration | `tableflow-polaris-demo` |
| Tópico | `rdv-polaris-transactions` |
| DLQ | `rdv-polaris-tableflow-dlq` |
| Conector | `datagen-polaris-demo`, quickstart TRANSACTIONS, AVRO |
| Catalog integration | `tableflow-polaris`, tipo `snowflake` en el CLI |

El container tiene que estar vacío cuando se habilita Tableflow. No uses `rdv-demo`.

## Polaris, antes de Confluent

`./polaris/desplegar.sh` levanta Apache Polaris en Docker en esta máquina. La primera corrida no necesita la cuenta de storage; la segunda, después de crear el ADLS, registra ese nombre en el catálogo. `./polaris/exponer.sh` le da un HTTPS público. Confluent no llega a localhost. El CLI lo habla con el mismo contrato que Snowflake Open Catalog. La guía paso a paso de Confluent está escrita para **Amazon S3** y para Open Catalog, y Snowflake ya no da de alta Open Catalog a cuentas nuevas. Esta POC no usa esa cuenta: usa Polaris, y el storage de las tablas sigue siendo ADLS, que es el storage que Tableflow documenta en Azure.

Polaris tiene que conocer el container como almacenamiento externo del warehouse, con un principal que pueda actualizar el catálogo. De esa configuración salen los cinco datos que pide Confluent:

- URL del catálogo, el endpoint REST de Polaris.
- Warehouse, el nombre del catálogo externo dentro de Polaris.
- Client ID y client secret de la conexión de servicio creada para Tableflow.
- Allowed scope con forma `PRINCIPAL_ROLE:<rol>`.

Sin un tópico Iceberg ya materializado, el sync de catálogo se queda en `pending`.

## Orden

1. Crea el resource group, la cuenta ADLS Gen2 y el container vacío `rdv-polaris` en la suscripción personal. Misma región y las mismas reglas de red que la primera demo: hierarchical namespace y acceso público habilitado. Un Basic no puede usar private endpoints.

2. Crea la provider integration `tableflow-polaris-demo` con el tenant de Azure. El Application ID recibe **Reader** y **Storage Blob Data Contributor** sobre la cuenta nueva. Espera **3 minutos**.

3. Crea el tópico `rdv-polaris-transactions`, una partición, `cleanup.policy=delete`. Arranca Datagen TRANSACTIONS en AVRO, sin registrar el esquema a mano. Habilita Tableflow en **Iceberg**, no en Delta:

```bash
confluent tableflow topic enable rdv-polaris-transactions \
  --cluster lkc-2ryr1m --environment env-3r253o \
  --storage-type AzureDataLakeStorageGen2 \
  --provider-integration <cspi-de-esta-poc> \
  --storage-account-name <cuenta-nueva> \
  --container-name rdv-polaris \
  --table-formats ICEBERG \
  --metadata-column-naming-scheme PORTABLE \
  --error-handling LOG \
  --log-target rdv-polaris-tableflow-dlq \
  --retention-ms 604800000
```

El script espera solo el subject (hasta 4 minutos) y el table location (hasta 2 minutos) en la primera POC. Aquí el comando no espera: cuando imprima la ruta, espera **1 minuto** y pausa el conector. El primer commit de un tópico corto es del orden de **5 minutos**.

4. Con el tópico ya en Syncing, publica el catálogo. No es `--catalogo`: ese flag es Unity Catalog.

```bash
confluent tableflow catalog-integration create tableflow-polaris \
  --type snowflake \
  --endpoint '<url-del-catalogo-polaris>' \
  --warehouse '<warehouse>' \
  --allowed-scope 'PRINCIPAL_ROLE:<rol>' \
  --client-id '<client-id>' \
  --client-secret '<client-secret>' \
  --cluster lkc-2ryr1m \
  --environment env-3r253o
```

Un cluster admite una integration por tipo de catálogo. Esta no choca con una de Unity Catalog, si algún día vuelven a convivir: son tipos distintos y tópicos distintos.

5. En Polaris, el warehouse debe mostrar la tabla bajo el schema `lkc-2ryr1m`, salvo que la integration fije otro namespace. Databricks se conecta a ese catálogo por Lakehouse Federation, lee la metadata y hace el `SELECT` contra ADLS. La tabla es de solo lectura. El workspace necesita su propia credencial sobre el container, y Polaris tiene que ser alcanzable desde Databricks: `localhost` no le sirve.

## Qué no hace esta POC

- No registra la tabla en Unity Catalog ni crea el workspace `dbw-tableflow-rdv-demo`.
- No lee el Delta de `rdv-demo`. Ese camino es la primera POC.
- No abre Private Link ni el Dedicated.
- No deja Polaris en Azure. El servidor es un contenedor local y el metastore es en memoria.

## Al terminar

1. `confluent tableflow catalog-integration delete <id> --force --cluster lkc-2ryr1m --environment env-3r253o`.
2. Deshabilita Tableflow en `rdv-polaris-transactions`, borra el conector, los tópicos, los subjects de esta POC y la provider integration `tableflow-polaris-demo`.
3. Borra `rg-tableflow-polaris-demo` y el service principal de esta POC en el tenant. No borres el de la primera si las dos están vivas.
4. `./polaris/desaprovisionar.sh` apaga el contenedor y el túnel. Confluent no los crea.
