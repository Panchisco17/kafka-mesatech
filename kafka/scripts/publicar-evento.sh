#!/usr/bin/env bash
# Publica un archivo JSON en un tópico con una key. Ejecutar EN la EC2 de Kafka (ec2-kafka).
# Uso: ./publicar-evento.sh solicitud.creada 1001 ../eventos/solicitud.creada.valido.json
set -euo pipefail
[ $# -eq 3 ] || { echo "Uso: $0 <topico> <key> <archivo.json>"; exit 1; }
TOPIC=$1; KEY=$2; FILE=$3
# El productor de consola lee una línea por mensaje: se compacta el JSON y se antepone la key
printf '%s|%s\n' "$KEY" "$(tr -d '\n' < "$FILE")" | docker exec -i kafka kafka-console-producer \
  --bootstrap-server kafka:29092 --topic "$TOPIC" \
  --property parse.key=true --property key.separator='|'
echo "Enviado a $TOPIC con key=$KEY ($FILE)"
