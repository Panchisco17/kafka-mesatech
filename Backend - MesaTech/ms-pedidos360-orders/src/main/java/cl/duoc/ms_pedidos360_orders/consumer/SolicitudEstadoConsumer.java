package cl.duoc.ms_pedidos360_orders.consumer;

import cl.duoc.ms_pedidos360_orders.dto.SolicitudEstadoCambiadoEvent;
import cl.duoc.ms_pedidos360_orders.kafka.OperacionLogger;
import cl.duoc.ms_pedidos360_orders.service.SeguimientoService;
import jakarta.validation.ConstraintViolation;
import jakarta.validation.Validator;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.kafka.annotation.KafkaListener;
import org.springframework.kafka.support.KafkaHeaders;
import org.springframework.messaging.handler.annotation.Header;
import org.springframework.messaging.handler.annotation.Payload;
import org.springframework.stereotype.Component;

import java.util.Set;
import java.util.TreeSet;
import java.util.stream.Collectors;

@Component
public class SolicitudEstadoConsumer {

    private final Validator validator;
    private final SeguimientoService service;
    private final OperacionLogger operacion;

    @Value("${app.kafka.group.solicitud-estado-cambiado}")
    private String grupo;

    /** Solo para reproducir el incidente de consumer lag: demora artificial por mensaje (0 = sin demora). */
    @Value("${app.kafka.demora-ms:0}")
    private long demoraMs;

    public SolicitudEstadoConsumer(Validator validator, SeguimientoService service, OperacionLogger operacion) {
        this.validator = validator;
        this.service = service;
        this.operacion = operacion;
    }

    @KafkaListener(topics = "${app.kafka.topic.solicitud-estado-cambiado}",
            groupId = "${app.kafka.group.solicitud-estado-cambiado}",
            containerFactory = "solicitudEstadoFactory")
    public void escuchar(@Payload SolicitudEstadoCambiadoEvent evento,
                         @Header(KafkaHeaders.RECEIVED_TOPIC) String topic,
                         @Header(KafkaHeaders.RECEIVED_PARTITION) int partition,
                         @Header(KafkaHeaders.OFFSET) long offset,
                         @Header(value = KafkaHeaders.RECEIVED_KEY, required = false) String key) throws InterruptedException {

        if (demoraMs > 0) {
            Thread.sleep(demoraMs);
        }

        // 1) Validar el payload ANTES de aplicar la regla
        Set<ConstraintViolation<SolicitudEstadoCambiadoEvent>> errores = validator.validate(evento);
        if (!errores.isEmpty()) {
            String campos = errores.stream().map(v -> v.getPropertyPath().toString())
                    .collect(Collectors.toCollection(TreeSet::new)).stream().collect(Collectors.joining(","));
            String motivos = errores.stream().map(ConstraintViolation::getMessage)
                    .collect(Collectors.toCollection(TreeSet::new)).stream().collect(Collectors.joining("; "));
            // Sin escritura de negocio y sin excepción: el offset avanza y el siguiente evento válido se procesa
            operacion.registrar("WARN", grupo, topic, partition, offset, key, evento.getEventId(),
                    "RECHAZADO_VALIDACION", campos, motivos);
            return;
        }

        // 2) Aplicar la regla (service) y persistir en RDS
        String resultado = service.registrarCambioEstado(evento);

        // 3) Registrar éxito solo después de guardar
        operacion.registrar("INFO", grupo, topic, partition, offset, key, evento.getEventId(), resultado, null, null);
    }
}
