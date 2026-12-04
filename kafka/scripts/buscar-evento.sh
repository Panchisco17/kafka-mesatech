#!/usr/bin/env bash
# Busca un eventId en el log operativo del servicio. Ejecutar EN la EC2 del servicio (ec2-solicitudes / ec2-catalogo).
# Uso: ./buscar-evento.sh <eventId>
set -euo pipefail
[ $# -eq 1 ] || { echo "Uso: $0 <eventId>"; exit 1; }
grep -h "$1" /opt/app/logs/operacion.jsonl*
