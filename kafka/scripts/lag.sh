#!/usr/bin/env bash
# Muestra por grupo y partición: CURRENT-OFFSET, LOG-END-OFFSET, LAG y el miembro asignado.
# Ejecutar EN la EC2 de Kafka. Uso: ./lag.sh            (los tres grupos)
#                                    ./lag.sh solicitudes-seguimiento-grupo
set -euo pipefail
GRUPOS=${1:-"solicitudes-seguimiento-grupo solicitudes-historial-grupo catalogo-revision-prioridad-grupo"}
for g in $GRUPOS; do
  echo "=== $(date -u +%Y-%m-%dT%H:%M:%SZ)  grupo: $g"
  docker exec kafka kafka-consumer-groups --bootstrap-server kafka:29092 --describe --group "$g"
done
