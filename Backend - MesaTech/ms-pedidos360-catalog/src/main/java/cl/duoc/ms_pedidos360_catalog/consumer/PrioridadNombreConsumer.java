package cl.duoc.ms_pedidos360_catalog.consumer;

import cl.duoc.ms_pedidos360_catalog.dto.PrioridadNombreCambiadoEvent;
import cl.duoc.ms_pedidos360_catalog.kafka.OperacionLogger;
import cl.duoc.ms_pedidos360_catalog.service.PrioridadService;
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
public class PrioridadNombreConsumer {

    private final Validator validator;
    private final PrioridadService service;
    private final OperacionLogger operacion;

    @Value("${app.kafka.group.prioridad-nombre-cambiado}")
    private String grupo;

    /** Solo para reproducir el incidente de consumer lag: demora artificial por mensaje (0 = sin demora). */
    @Value("${app.kafka.demora-ms:0}")
    private long demoraMs;

    public PrioridadNombreConsumer(Validator validator, PrioridadService service, OperacionLogger operacion) {
        this.validator = validator;
        this.service = service;
        this.operacion = operacion;
    }

    @KafkaListener(topics = "${app.kafka.topic.prioridad-nombre-cambiado}",
            groupId = "${app.kafka.group.prioridad-nombre-cambiado}",
            containerFactory = "prioridadFactory")
    public void escuchar(@Payload PrioridadNombreCambiadoEvent evento,
                         @Header(KafkaHeaders.RECEIVED_TOPIC) String topic,
                         @Header(KafkaHeaders.RECEIVED_PARTITION) int partition,
                         @Header(KafkaHeaders.OFFSET) long offset,
                         @Header(value = KafkaHeaders.RECEIVED_KEY, required = false) String key) throws InterruptedException {

        if (demoraMs > 0) {
            Thread.sleep(demoraMs);
        }

        // 1) Validar el payload ANTES de aplicar la regla
        Set<ConstraintViolation<PrioridadNombreCambiadoEvent>> errores = validator.validate(evento);
        if (!errores.isEmpty()) {
            String campos = errores.stream().map(v -> v.getPropertyPath().toString())
                    .collect(Collectors.toCollection(TreeSet::new)).stream().collect(Collectors.joining(","));
            String motivos = errores.stream().map(ConstraintViolation::getMessage)
                    .collect(Collectors.toCollection(TreeSet::new)).stream().collect(Collectors.joining("; "));
            operacion.registrar("WARN", grupo, topic, partition, offset, key, evento.getEventId(),
                    "RECHAZADO_VALIDACION", campos, motivos);
            return;
        }

        // 2) Aplicar la regla (service) y persistir en RDS
        String resultado = service.registrarRevision(evento);

        // 3) Registrar éxito solo después de guardar
        operacion.registrar("INFO", grupo, topic, partition, offset, key, evento.getEventId(), resultado, null, null);
    }
}
