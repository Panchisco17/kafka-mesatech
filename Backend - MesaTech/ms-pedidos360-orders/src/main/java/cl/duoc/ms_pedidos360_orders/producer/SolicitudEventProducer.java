package cl.duoc.ms_pedidos360_orders.producer;

import cl.duoc.ms_pedidos360_orders.dto.SolicitudCreadaEvent;
import cl.duoc.ms_pedidos360_orders.dto.SolicitudEstadoCambiadoEvent;
import cl.duoc.ms_pedidos360_orders.kafka.OperacionLogger;
import cl.duoc.ms_pedidos360_orders.model.Solicitud;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.kafka.core.KafkaTemplate;
import org.springframework.stereotype.Component;

import java.time.Instant;
import java.util.UUID;

/**
 * Publica los eventos de Solicitudes. La key es el id de la solicitud: Kafka calcula hash(key) para elegir
 * la partición, así que todos los eventos de una misma solicitud quedan en la misma partición y en orden.
 */
@Component
public class SolicitudEventProducer {

    private static final ObjectMapper MAPPER = new ObjectMapper();

    private final KafkaTemplate<String, String> kafkaTemplate;
    private final OperacionLogger operacion;

    @Value("${app.kafka.topic.solicitud-creada}")
    private String topicCreada;

    @Value("${app.kafka.topic.solicitud-estado-cambiado}")
    private String topicEstado;

    public SolicitudEventProducer(KafkaTemplate<String, String> kafkaTemplate, OperacionLogger operacion) {
        this.kafkaTemplate = kafkaTemplate;
        this.operacion = operacion;
    }

    public void publicarCreada(Solicitud s) {
        SolicitudCreadaEvent e = new SolicitudCreadaEvent();
        e.setEventId(UUID.randomUUID().toString());
        e.setFechaEvento(Instant.now().toString());
        e.setSolicitudId(s.getId());
        e.setCategoria(s.getCategoria());
        e.setPrioridad(s.getPrioridad() == null ? null : s.getPrioridad().trim().toUpperCase());
        e.setUsuarioSolicitante(s.getUsuarioSolicitante());
        enviar(topicCreada, String.valueOf(s.getId()), e.getEventId(), e);
    }

    public void publicarEstadoCambiado(Long solicitudId, String estadoAnterior, String estadoNuevo) {
        SolicitudEstadoCambiadoEvent e = new SolicitudEstadoCambiadoEvent();
        e.setEventId(UUID.randomUUID().toString());
        e.setFechaEvento(Instant.now().toString());
        e.setSolicitudId(solicitudId);
        e.setEstadoAnterior(estadoAnterior == null ? "CREADA" : estadoAnterior);
        e.setEstadoNuevo(estadoNuevo);
        enviar(topicEstado, String.valueOf(solicitudId), e.getEventId(), e);
    }

    private void enviar(String topic, String key, String eventId, Object evento) {
        try {
            String json = MAPPER.writeValueAsString(evento);
            kafkaTemplate.send(topic, key, json).whenComplete((resultado, error) -> {
                if (error != null) {
                    operacion.registrar("ERROR", null, topic, null, null, key, eventId,
                            "ENVIO_FALLIDO", null, error.getClass().getSimpleName());
                } else {
                    operacion.registrar("INFO", null, topic,
                            resultado.getRecordMetadata().partition(), resultado.getRecordMetadata().offset(),
                            key, eventId, "ENVIO_CONFIRMADO", null, null);
                }
            });
        } catch (Exception e) {
            // Kafka caído o sin metadatos (max.block.ms): la operación de negocio ya se guardó; queda el registro
            operacion.registrar("ERROR", null, topic, null, null, key, eventId,
                    "ENVIO_FALLIDO", null, e.getClass().getSimpleName());
        }
    }
}
