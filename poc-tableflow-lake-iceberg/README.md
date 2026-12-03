# Tableflow en Iceberg, con Spark y Trino

El tópico queda en Iceberg sobre un ADLS Gen2 vacío de eastus2. El catálogo es el Iceberg REST del propio Tableflow: no hay Unity Catalog ni Polaris. Spark y Trino leen la misma tabla, cada uno con su sesión, y los dos usan una aplicación de Azure que solo tiene Storage Blob Data Reader. Tableflow no entrega credenciales del lake.

Spark usa `ADLSFileIO`. Esa clase toma la credencial de las variables del SDK de Azure dentro del contenedor. Trino 476 usa OAuth con el host `https://login.microsoftonline.com`. El diagrama está en [diagramas/demo-iceberg-eastus2.drawio](diagramas/demo-iceberg-eastus2.drawio).

El cluster es el Basic público `lkc-2ryr1m`, environment `env-3r253o`. La sesión de Confluent tiene que ser `dennispaitan@bcp.com.pe`.

Esta carpeta no reutiliza los nombres de la POC Delta ni los de la POC Polaris.

## Orden

```bash
cd poc-tableflow-lake-iceberg
```

```bash
# Resource group, cuenta ADLS Gen2 y container vacío rdv-iceberg.
./azure/desplegar.sh
```

```bash
# Si el CLI pide correo, es dennispaitan@bcp.com.pe. La URL de SSO sale después.
confluent login --no-browser
```

```bash
# Provider integration tableflow-iceberg-demo. Imprime el Application ID.
./confluent/desplegar.sh
```

```bash
# Service principal de Confluent y los roles Reader y Storage Blob Data Contributor.
./azure/desplegar.sh --app-id <application-id>
```

Espera unos 3 minutos a que el rol propague.

```bash
# Tópico, Datagen TRANSACTIONS en AVRO y Tableflow en ICEBERG.
# Cuando la table location ya existe, espera 1 minuto y pausa Datagen.
# Si la ruta todavía no está, el primer commit tarda unos 5 minutos: vuelve a correr el mismo comando.
./confluent/desplegar.sh --cerrar
```

```bash
# Aplicación lectora, solo Storage Blob Data Reader. El secret queda en motores/lector.env.
./azure/desplegar.sh --lector
```

```bash
# API key de Tableflow y la URI del catálogo REST, en motores/catalogo.env.
./confluent/desplegar.sh --catalogo
```

Comprueba en Confluent Cloud, Tableflow, Cluster API access, que el host de esa URI es el que muestra la consola. Si no coincide, edita `TABLEFLOW_REST_URI` en `motores/catalogo.env` antes de seguir.

```bash
# Escribe la configuración de los dos motores y los levanta.
./motores/desplegar.sh
```

```bash
# Trino, en el puerto 8080.
docker exec -it tableflow-iceberg-trino trino
```

```sql
SELECT * FROM tableflow."lkc-2ryr1m"."rdv-iceberg-transactions" LIMIT 10;
```

```bash
# Spark. El notebook de la imagen queda en http://localhost:8888.
docker exec -it tableflow-iceberg-spark spark-sql
```

```sql
SELECT * FROM tf.`lkc-2ryr1m`.`rdv-iceberg-transactions` LIMIT 10;
```

Las dos sentencias están en `motores/consultas.sql`. El namespace es el id del cluster y el nombre de la tabla es el del tópico.

Para volver a publicar unos minutos y pausar de nuevo:

```bash
./confluent/desplegar.sh --reanudar
./confluent/desplegar.sh --pausar
```

## Qué queda en Azure

| Recurso | Nombre |
| --- | --- |
| Resource group | `rg-tableflow-iceberg-demo` |
| Storage account | `sttfice` más los primeros 8 hex de la suscripción |
| Container | `rdv-iceberg` |
| Aplicación lectora | `tableflow-iceberg-lector` |

La cuenta de Confluent recibe Reader y Storage Blob Data Contributor. La lectora solo recibe Storage Blob Data Reader. El rol de lectura puede tardar unos minutos en verse desde el motor.

## Apagar

```bash
./motores/desaprovisionar.sh
./confluent/desaprovisionar.sh
./azure/desaprovisionar.sh
```

Eso borra el conector, Tableflow en este tópico, los tópicos, la provider integration, las API keys de esta POC, el resource group y la aplicación lectora. No toca el cluster, la POC Delta ni la POC Polaris.
