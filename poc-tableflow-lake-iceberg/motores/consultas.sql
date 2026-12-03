-- El namespace es el id del cluster. El nombre de la tabla es el del tópico.
-- Spark:
SHOW NAMESPACES IN tf;
SELECT * FROM tf.`lkc-2ryr1m`.`rdv-iceberg-transactions` LIMIT 10;

-- Trino:
SHOW SCHEMAS FROM tableflow;
SELECT * FROM tableflow."lkc-2ryr1m"."rdv-iceberg-transactions" LIMIT 10;
