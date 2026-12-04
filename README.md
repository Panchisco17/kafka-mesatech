# MesaTech Cloud — EP3: seguimiento operativo con Apache Kafka

Extensión de la EP2 (React → API Gateway → BFF → Catálogo / Solicitudes, RabbitMQ, un RDS por microservicio)
con tres eventos Kafka. DSY1107 · Desarrollo Cloud Native I.

## 1. Arquitectura y responsables

| Componente | EC2 | Puerto | Notas |
|---|---|---|---|
| React (nginx, HTTPS) | `ec2-react` | 443 | MSAL + Entra ID |
| BFF | `ec2-bff` | 8080 | Spring Security, valida JWT y roles |
| Catálogo (ms1) | `ec2-catalogo` | 8082 | **Propietario de RDS Catálogo** (`rds-catalogo`) |
| Solicitudes (ms2) | `ec2-solicitudes` | 8081 | **Propietario de RDS Solicitudes** (`rds-solicitudes`) |
| RabbitMQ | `ec2-rabbitmq` | 5672 / 15672 | Flujo de categorías de la EP2 (sin cambios) |
| Kafka + Zookeeper + Kafka UI | `ec2-kafka` | 9092 / 8080 | cp-kafka 7.9.0, un broker |

Versiones: Ubuntu 24.04, Java 17, Spring Boot 4.0.8, MySQL en RDS (20 GB), Docker Compose en RabbitMQ y Kafka.
Cada servicio escribe **solo** en su propio RDS. Los consumidores de cada servicio no tocan el RDS del otro.

## 2. Tópicos, productores, consumidores y keys

Tres tópicos de negocio, **exactamente 3 particiones** cada uno, factor de replicación 1 (un broker).
La creación automática de tópicos está desactivada: se crean explícitamente (ver `deploy/mesatech-deploy.sh`).

| Hecho de negocio | Tópico | Produce (operación de negocio) | Consume y persiste | Key | Grupo de consumo |
|---|---|---|---|---|---|
| Se crea una solicitud | `solicitud.creada` | Solicitudes: `SolicitudService.crearSolicitud` | Solicitudes → tabla `seguimiento_solicitud` | id de la solicitud | `solicitudes-seguimiento-grupo` |
| Cambia el estado de una solicitud | `solicitud.estado-cambiado` | Solicitudes: `SolicitudService.actualizarEstado` | Solicitudes → tabla `historial_estado` | id de la solicitud | `solicitudes-historial-grupo` |
| Cambia el nombre de una prioridad | `prioridad.nombre-cambiado` | Catálogo: `PrioridadService.renombrar` | Catálogo → tabla `revision_prioridad` | id de la prioridad | `catalogo-revision-prioridad-grupo` |

### Por qué estas decisiones (necesidades de cada usuario)

- **Operador de soporte:** `seguimiento_solicitud.atencion` dice PREFERENTE o NORMAL, y `historial_estado.resultado`
  dice SALIO_DE_ATENCION o CONTINUA_EN_SEGUIMIENTO, con estado anterior y nuevo. Ambos en RDS Solicitudes, donde
  ya están las solicitudes.
- **Responsable del catálogo:** `revision_prioridad.resultado` distingue REQUIERE_REVISION de CORRECCION_DE_FORMATO,
  en RDS Catálogo, que es el dueño de las prioridades.
- **Equipo de producción:** cada operación genera una línea JSON en `logs/operacion.jsonl` con `eventId`, tópico,
  partición, offset y resultado; el `eventId` también está en la fila de RDS (columna `event_id`, única).
- **Un tópico por hecho, no por prioridad:** la pauta pide un tópico por hecho de negocio y tres particiones; la
  prioridad alta se distingue por la regla del consumidor y se guarda en RDS.
- **Cada servicio consume sus propios eventos:** así cada uno escribe solo en su RDS, y Kafka desacopla la operación
  HTTP (rápida) del procesamiento (puede atrasarse sin afectar a React).
- **Key = id de la entidad:** Kafka calcula `hash(key)` para elegir partición. Todos los eventos de una misma
  solicitud (o prioridad) caen en la misma partición y se leen en orden; entidades distintas se reparten entre las
  tres particiones.
- **Concurrencia 3 por tópico:** hay 3 particiones; tres hilos del mismo grupo leen una partición cada uno. Más de
  3 hilos quedarían ociosos.
- **Idempotencia:** `event_id` es único en cada tabla; un evento repetido se registra como DUPLICADO_IGNORADO.

## 3. Contratos JSON y validación

Un DTO por tópico (`dto/…Event.java`). El listener recibe el DTO tipado y lo valida con Bean Validation
(`spring-boot-starter-validation`) **antes** de aplicar la regla. Si es inválido: se registra
RECHAZADO_VALIDACION con `campo` y `motivo`, no se escribe nada en RDS, el offset avanza y el siguiente evento
válido con la misma key se procesa.

| Campo | Anotaciones | Justificación |
|---|---|---|
| `eventId` | `@NotBlank`, `@Pattern` UUID | Identifica el evento en logs y RDS; debe ser trazable |
| `fechaEvento` | `@NotBlank`, `@Pattern` ISO-8601 UTC | Momento de la operación; texto para no depender de módulos de fecha de Jackson |
| `solicitudId` / `prioridadId` | `@NotNull`, `@Positive` | Entidad afectada; un id no puede ser nulo, cero ni negativo |
| `categoria` | `@NotBlank`, `@Size(max=100)` | Texto libre acotado al largo de la columna |
| `prioridad` | `@NotBlank`, `@Pattern(ALTA\|MEDIA\|BAJA)` | Valores de negocio cerrados; define la atención preferente |
| `usuarioSolicitante` | `@NotBlank`, `@Size(max=150)` | Dato obligatorio; **nunca se escribe en los logs** |
| `estadoAnterior` / `estadoNuevo` | `@NotBlank`, `@Pattern` (CREADA, ASIGNADA, EN_PROCESO, RESUELTA, CERRADA) | Estados del flujo de la aplicación |
| `nombreAnterior` / `nombreNuevo` | `@NotBlank`, `@Size(max=30)`, `@Pattern` letras, dígitos, espacio, `-`, `_` | Admite espacios y mayúsculas para que una corrección de formato sea un evento válido; rechaza símbolos |

Seis archivos JSON de autoría del equipo en `kafka/eventos/` (válido e inválido por tópico). Cada inválido es JSON
bien formado con **un** valor que infringe el contrato:

| Tópico | Archivo inválido | Valor que infringe |
|---|---|---|
| `solicitud.creada` | `solicitud.creada.invalido.json` | `prioridad: "URGENTE"` |
| `solicitud.estado-cambiado` | `solicitud.estado-cambiado.invalido.json` | `estadoNuevo: "TERMINADA"` |
| `prioridad.nombre-cambiado` | `prioridad.nombre-cambiado.invalido.json` | `nombreNuevo: "Normal<script>"` |

## 4. Reglas de negocio (en los `service`)

- `SeguimientoService.registrarCreacion`: `prioridad == ALTA` → `PREFERENTE`; cualquier otra válida → `NORMAL`.
- `SeguimientoService.registrarCambioEstado`: `estadoNuevo` RESUELTA o CERRADA → `SALIO_DE_ATENCION`; otro cambio
  válido → `CONTINUA_EN_SEGUIMIENTO`. Se guardan estado anterior y nuevo.
- `PrioridadService.registrarRevision`: se quitan espacios y se pasa a minúsculas; si anterior y nuevo quedan
  iguales → `CORRECCION_DE_FORMATO`; si no → `REQUIERE_REVISION`.

## 5. Reintentos y rechazos

| Situación | Estrategia | Destino |
|---|---|---|
| Fallo transitorio (RDS caído, etc.) | `DefaultErrorHandler` + `FixedBackOff`: 3 reintentos, 1 s entre cada uno | Si se agotan: log `FALLO_TRANSITORIO_AGOTADO` y se avanza al siguiente offset |
| JSON ilegible o tipos incompatibles | Sin reintento (`ErrorHandlingDeserializer`) | Log `RECHAZADO_DESERIALIZACION`, campo `payload` |
| Valor que infringe el contrato | Sin reintento, sin excepción | Log `RECHAZADO_VALIDACION` con `campo` y `motivo` |
| Kafka caído al producir | `max.block.ms=5000`; la operación de negocio ya se guardó | Log `ENVIO_FALLIDO` en el servicio productor |

No hay tópico de errores auxiliar: el destino del rechazo es el log operativo.

## 6. Log operativo

Una línea JSON por evento en `/opt/app/logs/operacion.jsonl` de cada EC2 (también sale por consola). Campos:
`fechaUtc`, `nivel`, `servicio`, `grupo`, `topico`, `particion`, `offset`, `key`, `eventId`, `resultado`,
y `campo`/`motivo` en los rechazos. El éxito se registra **después** de guardar en RDS; el productor registra
`ENVIO_CONFIRMADO` o `ENVIO_FALLIDO`. No se registran tokens, claves ni datos personales (ni el correo del usuario).

Buscar un evento por `eventId` (en la EC2 del servicio):

```bash
kafka/scripts/buscar-evento.sh <eventId>        # o: grep <eventId> /opt/app/logs/operacion.jsonl
```

Y su efecto en RDS (conectado desde la EC2 del servicio al RDS correspondiente):

```sql
SELECT * FROM seguimiento_solicitud WHERE event_id = '<eventId>';   -- RDS Solicitudes
SELECT * FROM historial_estado      WHERE event_id = '<eventId>';   -- RDS Solicitudes
SELECT * FROM revision_prioridad    WHERE event_id = '<eventId>';   -- RDS Catálogo
```

## 7. Cómo reproducirlo

1. **Infraestructura:** en CloudShell, `deploy/mesatech-deploy.sh up` (ver `deploy/config.env.example`). Crea las 6 EC2,
   los 2 RDS, el API Gateway y los tres tópicos con 3 particiones. El repo se clona desde este mismo GitHub.
2. **Azure:** registrar la URI de React en MesaTech-Frontend (SPA) y asignar el rol Administrador al usuario.
3. **Rutas nuevas** (BFF y API Gateway): `GET /api/v1/prioridades` y `PUT /api/v1/prioridades/{id}`
   (cuerpo `{"nombre": "Urgente"}`, solo rol ADMINISTRADOR).
4. **Scripts de apoyo** (`kafka/scripts/`, se ejecutan en `ec2-kafka` salvo indicación): `publicar-evento.sh`,
   `publicar-lote.sh`, `lag.sh`; `buscar-evento.sh` en la EC2 del servicio.

## 8. Pruebas de aceptación

Completar «resultado obtenido» y «evidencia» con la ejecución real.

| # | Prueba | Entrada | Resultado esperado | Resultado obtenido | Evidencia |
|---|---|---|---|---|---|
| 1 | Continuidad | Crear categoría en React (admin) y una solicitud con ella | Categoría llega a Solicitudes por RabbitMQ; solicitud creada | | |
| 2 | v1/v2 y acceso sin token | `PUT /api/v1/…/estado` y `/api/v2/…/estado`; petición sin token | 200 en ambas versiones; 401 sin token | | |
| 3a | Creada, prioridad ALTA | Solicitud con prioridad ALTA | `seguimiento_solicitud.atencion = PREFERENTE`; log `ATENCION_PREFERENTE` | | |
| 3b | Creada, otra prioridad | Solicitud con prioridad MEDIA | `atencion = NORMAL` | | |
| 3c | Estado → RESUELTA/CERRADA | Pasar EN_PROCESO → RESUELTA | `resultado = SALIO_DE_ATENCION`, estados anterior y nuevo | | |
| 3d | Estado → otro | Pasar CREADA → ASIGNADA | `resultado = CONTINUA_EN_SEGUIMIENTO` | | |
| 3e | Prioridad: cambio real | `PUT /prioridades/2` `{"nombre":"Normal"}` | `REQUIERE_REVISION` | | |
| 3f | Prioridad: solo formato | `PUT /prioridades/2` `{"nombre":" normal "}` tras la anterior | `CORRECCION_DE_FORMATO` | | |
| 4 | Validación (×3 tópicos) | Archivo inválido y luego válido, misma key | Log `RECHAZADO_VALIDACION` con campo y motivo; sin fila nueva; el válido sí se guarda | | |
| 5 | Particiones y keys | Dos cambios de estado de la misma solicitud; entidades distintas | Misma partición y offsets crecientes; actividad en las 3 particiones | | |
| 6 | Asignación a miembros | `lag.sh` con los tres consumidores activos | 3 particiones asignadas a 3 hilos del grupo | | |

Para el punto 4: `./publicar-evento.sh solicitud.creada 1001 ../eventos/solicitud.creada.invalido.json` y luego
el `.valido.json` con la misma key.

## 9. Incidente de consumer lag

Reproducir en **un** tópico (`solicitud.creada`) mientras los otros dos siguen funcionando:

1. En `ec2-solicitudes`, añadir a `/etc/mesatech/app.env` `APP_KAFKA_DEMORA_MS=500` y
   `APP_KAFKA_CONCURRENCY=1`, y `sudo systemctl restart mesatech`. (La demora aplica a los tres consumidores del
   servicio; los otros dos tópicos de Solicitudes no se publican durante la prueba.)
2. Medir antes: `./lag.sh solicitudes-seguimiento-grupo` (hora, CURRENT-OFFSET, LOG-END-OFFSET, LAG por partición).
3. Publicar el lote: `./publicar-lote.sh 300`. Medir de nuevo con eventos pendientes, y otra vez al recuperarse.
4. Repetir con `APP_KAFKA_CONCURRENCY=3` y el mismo lote. Comparar volumen, asignaciones, tiempo de recuperación y
   tasa de lectura (mensajes por segundo = volumen / tiempo de recuperación).
5. Contrastar con RDS (`SELECT COUNT(*) FROM seguimiento_solicitud`) y con los rechazos del log.
6. Volver a la configuración normal (`APP_KAFKA_DEMORA_MS=0`, concurrencia 3) y reiniciar.

Lag = LOG-END-OFFSET − CURRENT-OFFSET; el total del grupo es la suma de las tres particiones.
Si el lag de una partición se mantiene alto: revisar el miembro asignado a esa partición (`lag.sh`), los reintentos
o `FALLO_TRANSITORIO_AGOTADO` en el log y la disponibilidad del RDS.

| Concurrencia | Hora | Partición | CURRENT-OFFSET | LOG-END-OFFSET | LAG | Observaciones |
|---|---|---|---|---|---|---|
| | | | | | | *(completar con la ejecución real)* |

## 10. Entrega

Commit evaluado, 6 archivos JSON (`kafka/eventos/`), configuración de tópicos y grupos (`application.properties` de
cada servicio y `deploy/mesatech-deploy.sh`), este README con las instrucciones, el informe breve con evidencias y
el archivo `operacion.jsonl` exportado de una ejecución real (copiarlo desde `/opt/app/logs/` de cada EC2).
