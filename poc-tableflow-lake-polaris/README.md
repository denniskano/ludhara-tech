# POC: Tableflow escribe Iceberg y Polaris es el catálogo

La corrida del 2 de diciembre de 2026 quedó desarmada. Tableflow llegó a escribir Iceberg en ADLS. La catalog integration no se creó: la API de Confluent rechazó el host del Polaris local. El dibujo de lo que se quiso hacer y el corte están en [demo-polaris-eastus2.md](demo-polaris-eastus2.md) y en [diagramas/demo-polaris-eastus2.drawio](diagramas/demo-polaris-eastus2.drawio).

Segunda POC, separada de [la demo Delta](../poc-tableflow-lake/demo-basic-eastus2.md). El cluster es el mismo Basic público de eastus2 (`env-3r253o`, `lkc-2ryr1m`). Cambia el formato y el catálogo: Tableflow materializa **Iceberg** en un ADLS nuevo, y quien publica la tabla es **Apache Polaris**.

Los scripts de esta carpeta no llaman a los de la POC Delta. Un tópico de Tableflow admite un solo formato, y aquellos escriben `salidas.env` con los nombres de Delta y publican en Unity Catalog.

Polaris no entra en el Dedicated privado. La catalog integration no está soportada por red privada, y en Azure el Iceberg REST Catalog de Tableflow no tiene Private Link. El porqué está en [04-polaris.md](../poc-tableflow-lake/04-polaris.md). Esta POC es pública a propósito.

Polaris corre en Docker en esta máquina y la consola queda en http://localhost:8080. La primera corrida de `./polaris/desplegar.sh` no crea recursos en Azure: el catálogo `tableflow_local` guarda los archivos en el disco del contenedor y el script comprueba que puede crear el namespace `prueba`. Ahí puedes detenerte. La cuenta de storage solo se crea con `./azure/desplegar.sh`, y se registra en el catálogo `tableflow_polaris` al volver a correr el script de Polaris. Confluent Cloud no llega a `localhost`: un túnel de Cloudflare le da un HTTPS mientras la máquina sigue despierta.

## Orden

```bash
# Levanta Polaris en esta máquina y su consola en http://localhost:8080.
# La primera vez construye la consola; Apache no publica esa imagen.
# Crea el catálogo tableflow_local, el principal tableflow_writer y el
# namespace prueba. No toca Azure. Entra con el client id root; el secret
# está en polaris/root.env. Aquí puedes detenerte.
./polaris/desplegar.sh

# Crea el resource group, la cuenta ADLS y el container vacío rdv-polaris.
./azure/desplegar.sh

# Registra esa cuenta en el catálogo tableflow_polaris. El principal se conserva.
./polaris/desplegar.sh

# Publica un HTTPS para que Confluent llegue a este Polaris. La URL cambia
# cada vez que se abre el túnel. Hace falta cloudflared.
./polaris/exponer.sh

# Crea la provider integration tableflow-polaris-demo e imprime el Application ID.
./confluent/desplegar.sh

# Crea ese service principal en el tenant y le asigna Reader y Storage Blob
# Data Contributor. Espera unos 3 minutos a que los roles propaguen.
./azure/desplegar.sh --app-id <application-id>

# Crea el tópico, deja correr Datagen hasta el subject, habilita Tableflow en
# Iceberg y, cuando imprime el table location, espera un minuto y pausa el
# conector. Si la ruta todavía no está, Datagen sigue: vuelve a correrlo.
./confluent/desplegar.sh --cerrar

# Publica la tabla en Polaris. Sin table location no la crea.
# En la corrida de diciembre de 2026 la API respondió 400: el host tiene
# que terminar en .snowflakecomputing.com. El túnel no cumple eso.
./confluent/desplegar.sh --polaris

# Para volver a publicar mensajes, y pausar cuando haya unas decenas.
./confluent/desplegar.sh --reanudar
./confluent/desplegar.sh --pausar
```

## Qué se comprueba

En el warehouse de Polaris la tabla aparece bajo el schema `lkc-2ryr1m`. El nombre es el del tópico, `rdv-polaris-transactions`, y es de solo lectura. Databricks se integra con Polaris, lee ahí la metadata y consulta el ADLS con una credencial propia. Con BYOS ni el Iceberg REST de Tableflow ni Polaris entregan esas credenciales.

## Nombres

| Pieza | Valor |
|---|---|
| Environment | `env-3r253o` |
| Cluster | `lkc-2ryr1m`, Basic, público, eastus2 |
| Suscripción | `sub-denniskano` |
| Resource group | `rg-tableflow-polaris-demo` |
| Storage account | `sttfpol` más los primeros 8 hex de la suscripción, ADLS Gen2, HNS, acceso público de red, eastus2 |
| Container | `rdv-polaris`, vacío y exclusivo |
| Provider integration | `tableflow-polaris-demo` |
| Tópico | `rdv-polaris-transactions` |
| DLQ | `rdv-polaris-tableflow-dlq` |
| Conector | `datagen-polaris-demo`, quickstart TRANSACTIONS, AVRO |
| Catalog integration | `tableflow-polaris` |

El container no puede ser `rdv-demo`. Los scripts se niegan a usar el resource group, la cuenta o el Application ID de la POC Delta.

## Al terminar

```bash
# Borra el conector, Tableflow, los tópicos, los subjects, la catalog
# integration y la provider integration de esta POC.
./confluent/desaprovisionar.sh

# Borra el resource group y el service principal de esta POC. Si ese
# Application ID también está en la POC Delta, lo deja.
./azure/desaprovisionar.sh

# Apaga el contenedor, el túnel y polaris.env si apuntaba a este servidor.
./polaris/desaprovisionar.sh
```

El diseño de los cinco datos que pide Confluent y el comando que ejecuta `--polaris` están en [demo-polaris-eastus2.md](demo-polaris-eastus2.md).
