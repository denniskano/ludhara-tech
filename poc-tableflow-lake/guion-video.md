# Guion: recorrido de la demo Tableflow en eastus2

Recorrido de unos 12 minutos, más las preguntas. Se muestra el camino de una fila, no el alta. El cluster ya existe: Basic, público, eastus2, environment `env-3r253o`, cluster `lkc-2ryr1m`.

Esta toma demuestra el camino A de [05-caminos-rdv.md](05-caminos-rdv.md): Tableflow materializa un tópico con esquema como tabla Delta en ADLS, y Databricks la lee. La red de esta demo es pública a propósito. El diseño del banco, Dedicated con Private Link, se explica si preguntan; no se muestra porque este cluster Basic no lo tiene.

Antes de grabar:

- Datagen en Pause, el SQL warehouse ya arrancado y el table location copiado.
- El despliegue deja el conector en pausa. Si el tópico está vacío, publícalo y vuelve a pausarlo. Espera unos 5 minutos a que aparezcan `_delta_log` y `.parquet` antes de grabar el `SELECT`.

```bash
./confluent/desplegar.sh --reanudar
./confluent/desplegar.sh --pausar
```

- No abras `salidas.env` ni el secret del principal.

## Apertura

Di esto, y señala el diagrama [diagramas/demo-publica-eastus2.drawio](diagramas/demo-publica-eastus2.drawio) si lo tienes a mano:

Un tópico de Confluent Cloud en eastus2 queda como tabla Delta en una cuenta ADLS Gen2 de la misma región. Tableflow es quien escribe los Parquet y el `_delta_log`. Unity Catalog solo registra esa carpeta. Databricks lee los archivos; no los copia y no consume el tópico.

Esta corrida usa un cluster Basic con red pública para poder ver el camino de punta a punta. En el Dedicated del banco el dato no sale a internet: entra por Private Link y Tableflow escribe el lake por un Egress Private Link Gateway. El formato y el catálogo son los mismos.

## 1. Confluent Cloud, el origen

Entra al environment `env-3r253o` y al cluster `lkc-2ryr1m`. Di la región y que es Basic público.

Abre el tópico `rdv-demo-transactions`. En Messages, enseña filas con `transaction_id`, `card_id`, `user_id`, `purchase_id` y `store_id`.

Qué decir: esto es la capa cruda. Una partición, `cleanup.policy=delete`, así que Tableflow trabaja en APPEND: cada evento es una fila nueva. Un tópico compactado pasaría a UPSERT y guardaría solo la última versión de cada clave. Eso ya no es RDV.

En Schema Registry, el subject `rdv-demo-transactions-value`. El value es `datagen.example.transactions`. La key es `transaction_id` (`long`). El value repite ese campo y agrega `card_id` (`long`), `user_id` (`string`), `purchase_id` (`long`) y `store_id` (`int`). No hay timestamp de negocio; el tiempo del evento, para esta demo, es el de Kafka.

En Connectors, `datagen-rdv-demo` en Pause. Es un Datagen Source, plantilla Transactions, salida AVRO, `schema.keyfield=transaction_id`, una tarea. Está en pausa para que la tabla no siga creciendo durante la explicación. El esquema lo registró el conector al publicar; Tableflow no arranca sin subject de key y value.

Si preguntan:

- **¿Por qué AVRO y no JSON suelto?** Tableflow exige esquema en Schema Registry: Avro, Protobuf o JSON Schema. Un tópico sin contrato no se habilita.
- **¿Desde qué offset materializa?** Desde el principio del log. El tópico tiene que poder leerse desde el offset cero.
- **¿Quién produjo los datos?** Datagen, solo para la demo. En el banco el productor es la aplicación. Tableflow no distingue el origen: lee el log.
- **¿Por qué una sola partición?** Para que la demo sea fácil de seguir. `cflt_metadata_partition` en 0 es esa partición. Con más particiones, cada una sigue siendo una columna de metadata, no un archivo aparte que elija el equipo.

## 2. Tableflow, el puente

En el mismo tópico, pestaña Tableflow.

Muestra formato Delta, la provider integration `tableflow-rdv-demo`, la cuenta `sttfrdvb4f55447` y el container `rdv-demo`.

Quédate en el storage location:

```text
abfss://rdv-demo@sttfrdvb4f55447.dfs.core.windows.net/<segmento>/<segmento>/<org>/<env>/<lkc>/v1/<uuid>
```

Qué decir: Tableflow elige esa carpeta. No se puede pedir `rdv/<dominio>/<tópico>`. El container estaba vacío al habilitarlo; objetos previos impiden el arranque o se pierden. Varios tópicos pueden compartir la misma provider integration y la misma cuenta, y cada uno recibe su propio prefijo. Una vez habilitado, ese tópico no cambia de container.

Señala las columnas `cflt_metadata_topic`, `cflt_metadata_partition`, `cflt_metadata_offset` y `cflt_metadata_timestamp` si están a la vista. El naming es `PORTABLE`. Son el origen del evento dentro de la fila. RDV se consulta con el dato de negocio y con el offset al lado.

Errores en modo `LOG` hacia `rdv-demo-tableflow-dlq`. El default de Tableflow es `SUSPEND`, que detiene la materialización del tópico entero ante un registro incompatible. Aquí un registro malo va a la DLQ y el resto sigue. `retention_ms` de 7 días conserva snapshots para time travel; no borra filas.

La frescura de un tópico corto es del orden de 5 minutos, best-effort, porque el segmento de Kafka todavía no se llenó.

Si preguntan:

- **¿Por qué Delta y no Iceberg?** El lector de este camino es Databricks con Unity Catalog, y ese catálogo registra Delta. Iceberg es el otro formato, un tópico elige uno solo, y su catálogo (el REST de Tableflow o Polaris) no tiene Private Link en Azure. Esa es la segunda POC, no esta toma.
- **¿Exactly-once?** En APPEND, sí: cada registro del log es una fila, una vez. UPSERT, con `cleanup.policy=compact`, deja la última versión de la clave y ya no es el crudo.
- **¿Evoluciona el esquema?** Durante la materialización, backward-transitive: una columna nueva entra como opcional con default `null`, y se puede ensanchar `int` a `long` o `float` a `double`. Un cambio fuera de eso suspende el tópico. Poner el subject en compatibilidad `NONE` no habilita evoluciones que Tableflow no sepa escribir.
- **¿Se pueden borrar los Parquet a mano?** No mientras la tabla está activa. Se corrompe. Al deshabilitar Tableflow, la limpieza sigue la retención; en storage propio se puede borrar el prefijo después.
- **¿Tableflow transforma?** No. Filtrar, deduplicar o joinear es otro camino: Flink escribe otro tópico y ese lleva Tableflow, o Databricks lee Kafka y escribe la Delta. Flink no escribe el lake.

## 3. La integración con Azure

Integrations → Provider Integrations → `tableflow-rdv-demo`, estado Created.

Qué decir: la integración vive en el environment, no en el tópico. Confluent aporta una aplicación multi-tenant. En nuestro tenant eso es un service principal, y sobre la cuenta de storage tiene Reader y Storage Blob Data Contributor. Con esos dos roles Tableflow crea los archivos. La validación del asistente solo comprueba que el principal existe en el tenant.

No abras el application id.

Si preguntan:

- **¿El rol de datos puede limitarse al container?** La documentación pide los dos roles sobre la cuenta. Bajar el de datos al container es una decisión de gobierno; si la validación falla, el rol vuelve a la cuenta.
- **¿Databricks usa el mismo principal?** No. Databricks entra con su Access Connector y Storage Blob Data Reader. Lee. Quien escribe los Parquet sigue siendo Tableflow.
- **¿Por qué la cuenta acepta red pública?** Este Basic no puede crear los private endpoints de Tableflow hacia storage. Esos endpoints existen en Enterprise y Dedicated. Si en el diseño final el storage queda en "solo redes seleccionadas" sin esos endpoints, Tableflow no escribe.

## 4. Azure, los archivos

Portal, resource group `rg-tableflow-rdv-demo`, región East US 2. Cuenta `sttfrdvb4f55447`.

En Configuration, hierarchical namespace activo. Qué decir: sin eso la cuenta no es ADLS Gen2 y Tableflow no la acepta. La redundancia de la demo es LRS. El cifrado en reposo es el de Azure, sin una opción extra en Tableflow.

Containers → `rdv-demo` → Storage browser. Baja por el prefijo del storage location hasta `_delta_log/*.json` y los `.parquet`.

Qué decir: la tabla es esto. `_delta_log` es el commit. Los Parquet son los datos. No hay una segunda copia dentro de Databricks ni dentro de Confluent. La raíz del container no es la tabla; el `LOCATION` es la carpeta completa que asignó Tableflow.

En Access control (IAM), muestra los dos roles del principal de Confluent. Menciona, sin buscar el otro principal, que el Access Connector de Databricks está en Reader de datos.

Si preguntan:

- **¿Por qué el mismo resource group tiene el workspace?** Para la demo. Storage, Access Connector y workspace Premium están juntos y en eastus2. En el banco el lake y el workspace pueden vivir en otra suscripción; lo que no se separa es la región.
- **¿Quién ve los archivos si `az` dice acceso denegado?** El portal los muestra. El CLI con `--auth-mode login` exige Storage Blob Data Reader, Contributor u Owner sobre la cuenta para el usuario que consulta.

## 5. Databricks y Unity Catalog

Entra al workspace con el mismo usuario de Azure. Catálogo `dbw_tableflow_rdv_demo`.

Enseña el external location `loc_rdv_demo`. Apunta a `abfss://rdv-demo@sttfrdvb4f55447.dfs.core.windows.net/` y está limitado a lectura. La credencial detrás es `cred_rdv_demo`, un Access Connector.

Qué decir: Unity Catalog no almacena la tabla. El external location le dice al motor de qué carpeta puede leer. Read-only evita que un job de Databricks escriba encima de Tableflow.

Hay dos registros. Muéstralos los dos y di para qué existe cada uno:

- `rdv.transactions` se creó a mano con `CREATE EXTERNAL TABLE ... USING DELTA LOCATION` sobre el storage location completo. El schema `rdv` lo elige el equipo del lake. Este es el registro que cierra también con un workspace sin endpoint público: se ejecuta una vez, y los commits siguientes se ven solos.
- El schema `lkc-2ryr1m` lo publicó Confluent con la catalog integration `tableflow-rdv-uc`. El nombre del schema es el id del cluster. El principal `tableflow-rdv-sp` tiene, sobre el catálogo, Data Editor y EXTERNAL USE SCHEMA, y sobre el external location, CREATE EXTERNAL TABLE, READ FILES, WRITE FILES y EXTERNAL USE LOCATION. `WRITE FILES` le permite crear el objeto en el catálogo por la API de Unity Catalog. Los Parquet los sigue escribiendo Tableflow.

Si preguntan:

- **¿Por qué dos tablas?** Para mostrar las dos formas. En el banco, con el workspace en red privada, la integración automática no aplica: Confluent documenta que Unity Catalog en red privada no recibe ese sync, y el workspace de la integración tiene que ser accesible por internet. El camino que queda es el `CREATE EXTERNAL TABLE` manual. Cada tópico nuevo es otro `CREATE`, porque cada uno tiene su prefijo. `DROP TABLE` de una external table no borra los archivos.
- **¿El SELECT copia datos al warehouse?** No. El warehouse lee los Parquet por el external location. El resultado de la consulta no vuelve a Confluent.
- **¿Iceberg en este catálogo?** Esta integración publica tópicos Delta. Una external table Iceberg no es el sustituto documentado.

## 6. El SELECT

SQL Editor. El warehouse Serverless Starter Warehouse ya está en marcha. **Run all** pide el cómputo: SQL Warehouse, Serverless Starter Warehouse, Start, attach and run.

```sql
SELECT transaction_id, card_id, user_id, purchase_id, store_id,
       cflt_metadata_partition, cflt_metadata_offset, cflt_metadata_timestamp
FROM dbw_tableflow_rdv_demo.rdv.transactions;
```

Qué decir, con las filas en pantalla: a la izquierda está el evento tal como salió del tópico. A la derecha, el origen: partición 0, el offset y el timestamp de Kafka. Esa fila es la RDV. Si el conteo se queda corto respecto de Messages, el commit de los últimos registros todavía no cerró; son unos 5 minutos. Se espera y se repite. No se fuerza en cámara.

## Cierre

Tableflow escribe un commit Delta en ADLS. Unity Catalog registra esa carpeta una vez. Databricks consulta. El tópico sigue siendo el sistema de origen; la tabla no lo reemplaza para los consumidores operativos.

Si queda tiempo, una frase sobre el diseño final: en el Dedicated, los productores ya entran por Private Link, Tableflow escribe el lake por un gateway de egress con access points `blob` y `dfs`, y Databricks lee `dfs` por su propio private endpoint. El `SELECT` es el mismo.

## Si preguntan por los otros caminos

Tenlos a mano. No los abras salvo que salgan.

| Pregunta | Respuesta |
|---|---|
| ¿Y Kafka Connect al ADLS? | El sink fully managed escribe archivos (Avro, Parquet, JSON o Bytes), no una tabla Delta. Sirve sin esquema, con carpeta propia o con WORM. Databricks arma la Delta después, por ejemplo con Auto Loader. En Dedicated, ese conector usa otro egress: un Private Link Endpoint hacia `dfs`, distinto del gateway de Tableflow. |
| ¿Y si Databricks lee el tópico? | Structured Streaming o Lakeflow Connect. Tiene sentido cuando la ingesta filtra, deduplica o joinea. Si el evento no se transforma, se paga cómputo de ingesta para escribir lo que Tableflow ya deja en el lake. |
| ¿Flink? | Flink escribe otro tópico. El último metro al lake lo hace Tableflow o uno de los otros caminos. |
| ¿Polaris? | Catálogo Iceberg. Confluent puede publicar ahí la metadata, y los Parquet siguen siendo los de Tableflow. Esa integración de catálogo no está soportada por red privada, y en Azure el Iceberg REST de Tableflow tampoco tiene Private Link. Por eso el catálogo de este diseño es Unity Catalog y el formato es Delta. Polaris está en la otra POC, pública. |
| ¿Un tópico en Delta e Iceberg a la vez? | No. Un formato por tópico. En el mismo cluster pueden convivir tópicos de los dos formatos y compartir la provider integration. |
| ¿La demo es el diseño de producción? | Es el camino del dato: tópico con esquema, Delta, ADLS, Unity Catalog, lectura. La red de producción es la del Dedicated. Este Basic existe para verlo sin private endpoints. |
