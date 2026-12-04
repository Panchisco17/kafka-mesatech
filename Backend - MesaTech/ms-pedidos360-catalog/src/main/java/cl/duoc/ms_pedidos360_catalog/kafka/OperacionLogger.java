package cl.duoc.ms_pedidos360_catalog.kafka;

import com.fasterxml.jackson.databind.ObjectMapper;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Component;

import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * Escribe una línea JSON por operación Kafka en el logger "operacion" (archivo logs/operacion.jsonl
 * según logback-spring.xml). Nunca recibe tokens, claves ni datos personales.
 */
@Component
public class OperacionLogger {

    private static final Logger LOG = LoggerFactory.getLogger("operacion");
    private static final ObjectMapper MAPPER = new ObjectMapper();

    @Value("${spring.application.name}")
    private String servicio;

    public void registrar(String nivel, String grupo, String topico, Integer particion, Long offset,
                          String key, String eventId, String resultado, String campo, String motivo) {
        Map<String, Object> linea = new LinkedHashMap<>();
        linea.put("fechaUtc", Instant.now().toString());
        linea.put("nivel", nivel);
        linea.put("servicio", servicio);
        put(linea, "grupo", grupo);
        put(linea, "topico", topico);
        put(linea, "particion", particion);
        put(linea, "offset", offset);
        put(linea, "key", key);
        put(linea, "eventId", eventId);
        put(linea, "resultado", resultado);
        put(linea, "campo", campo);
        put(linea, "motivo", motivo);
        try {
            LOG.info(MAPPER.writeValueAsString(linea));
        } catch (Exception e) {
            LOG.error("No se pudo serializar el registro de operación: {}", e.getClass().getSimpleName());
        }
    }

    private static void put(Map<String, Object> m, String k, Object v) {
        if (v != null) {
            m.put(k, v);
        }
    }
}
