package cl.duoc.ms_pedidos360_catalog.publisher;

import cl.duoc.ms_pedidos360_catalog.dto.PrioridadNombreCambiadoEvent;
import cl.duoc.ms_pedidos360_catalog.kafka.OperacionLogger;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.kafka.core.KafkaTemplate;
import org.springframework.stereotype.Component;

import java.time.Instant;
import java.util.UUID;

/** Publica prioridad.nombre-cambiado con key = id de la prioridad. */
@Component
public class PrioridadKafkaPublisher {

    private static final ObjectMapper MAPPER = new ObjectMapper();

    private final KafkaTemplate<String, String> kafkaTemplate;
    private final OperacionLogger operacion;

    @Value("${app.kafka.topic.prioridad-nombre-cambiado}")
    private String topic;

    public PrioridadKafkaPublisher(KafkaTemplate<String, String> kafkaTemplate, OperacionLogger operacion) {
        this.kafkaTemplate = kafkaTemplate;
        this.operacion = operacion;
    }

    public void publicarNombreCambiado(Long prioridadId, String nombreAnterior, String nombreNuevo) {
        PrioridadNombreCambiadoEvent e = new PrioridadNombreCambiadoEvent();
        e.setEventId(UUID.randomUUID().toString());
        e.setFechaEvento(Instant.now().toString());
        e.setPrioridadId(prioridadId);
        e.setNombreAnterior(nombreAnterior);
        e.setNombreNuevo(nombreNuevo);
        String key = String.valueOf(prioridadId);
        try {
            String json = MAPPER.writeValueAsString(e);
            kafkaTemplate.send(topic, key, json).whenComplete((resultado, error) -> {
                if (error != null) {
                    operacion.registrar("ERROR", null, topic, null, null, key, e.getEventId(),
                            "ENVIO_FALLIDO", null, error.getClass().getSimpleName());
                } else {
                    operacion.registrar("INFO", null, topic,
                            resultado.getRecordMetadata().partition(), resultado.getRecordMetadata().offset(),
                            key, e.getEventId(), "ENVIO_CONFIRMADO", null, null);
                }
            });
        } catch (Exception ex) {
            operacion.registrar("ERROR", null, topic, null, null, key, e.getEventId(),
                    "ENVIO_FALLIDO", null, ex.getClass().getSimpleName());
        }
    }
}
