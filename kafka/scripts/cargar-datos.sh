#!/usr/bin/env bash
# Carga datos de ejemplo usando la API pública (así se disparan RabbitMQ y Kafka como en un uso real).
# Ejecutar en CloudShell con el token de un usuario ADMINISTRADOR:
#   TOKEN='eyJ...' ./cargar-datos.sh
# Opcional: API='https://.../desarrollo'  USUARIO='correo@dominio'
set -uo pipefail
API=${API:-https://kxwe1ubjd7.execute-api.us-east-1.amazonaws.com/desarrollo}
USUARIO=${USUARIO:-soporte@mesatech.cl}
[ -n "${TOKEN:-}" ] || { echo "Falta TOKEN. Uso: TOKEN='eyJ...' $0"; exit 1; }
TOKEN=${TOKEN#Bearer }

# llamar METODO RUTA CUERPO  -> imprime el código HTTP en stderr y el cuerpo en stdout
llamar() {
  local metodo=$1 ruta=$2 cuerpo=${3:-} salida codigo
  salida=$(curl -s -m 20 -w '\n%{http_code}' -X "$metodo" "$API$ruta" \
    -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' ${cuerpo:+-d "$cuerpo"})
  codigo=${salida##*$'\n'}
  if [ "$codigo" = 401 ]; then echo "401: el token venció o no es válido. Copia uno nuevo de React (F12 > Network)." >&2; exit 1; fi
  if [ "$codigo" = 403 ]; then echo "403: este usuario no tiene rol ADMINISTRADOR." >&2; exit 1; fi
  echo "  [$codigo] $metodo $ruta" >&2
  printf '%s' "${salida%$'\n'*}"
}
id_de() { grep -o '"id":[0-9]*' | head -1 | cut -d: -f2; }

echo "== Categorías"
for c in "Bases de Datos:ALTA" "Redes y Conectividad:ALTA" "Hardware:MEDIA" "Software y Licencias:MEDIA" \
         "Cuentas y Accesos:ALTA" "Impresoras:BAJA" "Correo Electrónico:MEDIA" "Seguridad:ALTA"; do
  llamar POST /api/v1/categorias "{\"nombre\":\"${c%%:*}\",\"prioridad\":\"${c##*:}\"}" >/dev/null
done
echo "(espero 3 s a que RabbitMQ copie las categorías a Solicitudes)"; sleep 3

echo "== Productos"
for p in "Teclado mecánico:24990" "Mouse inalámbrico:12990" "Monitor 24 pulgadas:129990" "Notebook 14 pulgadas:549990" \
         "Router WiFi 6:69990" "Switch 8 puertos:34990" "SSD 1 TB:79990" "Audífonos con micrófono:29990"; do
  llamar POST /api/v1/productos "{\"nombre\":\"${p%%:*}\",\"precio\":${p##*:}}" >/dev/null
done

echo "== Solicitudes"
IDS=()
i=0
while IFS='|' read -r titulo desc cat prio; do
  r=$(llamar POST /api/v1/solicitudes \
    "{\"titulo\":\"$titulo\",\"descripcion\":\"$desc\",\"categoria\":\"$cat\",\"prioridad\":\"$prio\",\"usuarioSolicitante\":\"$USUARIO\",\"estado\":\"CREADA\"}")
  IDS+=("$(printf '%s' "$r" | id_de)")
done <<'LISTA'
Consulta lenta en reportes|La consulta mensual tarda más de 5 minutos|Bases de Datos|ALTA
Sin conexión en oficina 2|Se cae el WiFi cada 10 minutos|Redes y Conectividad|ALTA
Cambio de teclado|El teclado dejó de responder|Hardware|BAJA
Instalar licencia de diseño|Se requiere licencia para el equipo de marketing|Software y Licencias|MEDIA
No puedo iniciar sesión|La cuenta quedó bloqueada tras cambiar la clave|Cuentas y Accesos|ALTA
Impresora sin tinta|La impresora del piso 3 no imprime|Impresoras|BAJA
Correo no sincroniza|El correo no llega al celular|Correo Electrónico|MEDIA
Alerta de acceso sospechoso|Intentos de ingreso desde una IP desconocida|Seguridad|ALTA
LISTA

echo "== Cambios de estado (v2)"
cambiar() { llamar PUT "/api/v2/solicitudes/$1/estado" "{\"estado\":\"$2\"}" >/dev/null; }
[ -n "${IDS[0]:-}" ] && for e in ASIGNADA EN_PROCESO RESUELTA; do cambiar "${IDS[0]}" $e; done
[ -n "${IDS[1]:-}" ] && for e in ASIGNADA EN_PROCESO RESUELTA CERRADA; do cambiar "${IDS[1]}" $e; done
[ -n "${IDS[2]:-}" ] && cambiar "${IDS[2]}" ASIGNADA
[ -n "${IDS[3]:-}" ] && for e in ASIGNADA EN_PROCESO; do cambiar "${IDS[3]}" $e; done

echo; echo "Listo. Solicitudes creadas con id: ${IDS[*]}"
