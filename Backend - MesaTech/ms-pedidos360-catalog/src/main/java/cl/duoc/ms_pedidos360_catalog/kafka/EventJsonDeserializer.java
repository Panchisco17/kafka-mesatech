package cl.duoc.ms_pedidos360_catalog.kafka;

import com.fasterxml.jackson.databind.DeserializationFeature;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.apache.kafka.common.errors.SerializationException;
import org.apache.kafka.common.serialization.Deserializer;

import java.io.IOException;

/** Convierte el JSON del mensaje al DTO tipado. La validación se hace después, en el listener. */
public class EventJsonDeserializer<T> implements Deserializer<T> {

    private static final ObjectMapper MAPPER = new ObjectMapper()
            .configure(DeserializationFeature.FAIL_ON_UNKNOWN_PROPERTIES, false);

    private final Class<T> type;

    public EventJsonDeserializer(Class<T> type) {
        this.type = type;
    }

    @Override
    public T deserialize(String topic, byte[] data) {
        if (data == null) {
            return null;
        }
        try {
            return MAPPER.readValue(data, type);
        } catch (IOException e) {
            // No se incluye el contenido del mensaje para no filtrar datos personales en los logs
            throw new SerializationException("JSON ilegible o con tipos incompatibles en el tópico " + topic
                    + " (" + e.getClass().getSimpleName() + ")");
        }
    }
}
