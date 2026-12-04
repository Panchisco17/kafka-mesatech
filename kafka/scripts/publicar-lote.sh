#!/usr/bin/env bash
# Publica N eventos solicitud.creada válidos con keys 1..N (prioridades rotando ALTA/MEDIA/BAJA).
# Sirve para reproducir el incidente de consumer lag. Ejecutar EN la EC2 de Kafka.
# Uso: ./publicar-lote.sh 300
set -euo pipefail
N=${1:-100}
PRIOS=(ALTA MEDIA BAJA)
for i in $(seq 1 "$N"); do
  printf '%s|{"eventId":"%s","fechaEvento":"%s","solicitudId":%s,"categoria":"Lote","prioridad":"%s","usuarioSolicitante":"lote@mesatech.cl"}\n' \
    "$i" "$(cat /proc/sys/kernel/random/uuid)" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$i" "${PRIOS[$((i % 3))]}"
done | docker exec -i kafka kafka-console-producer --bootstrap-server kafka:29092 --topic solicitud.creada \
  --property parse.key=true --property key.separator='|'
echo "Publicados $N eventos en solicitud.creada"
