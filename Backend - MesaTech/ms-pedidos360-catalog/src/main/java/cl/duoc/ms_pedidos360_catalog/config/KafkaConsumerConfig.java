package cl.duoc.ms_pedidos360_catalog.config;

import cl.duoc.ms_pedidos360_catalog.dto.PrioridadNombreCambiadoEvent;
import cl.duoc.ms_pedidos360_catalog.kafka.EventJsonDeserializer;
import cl.duoc.ms_pedidos360_catalog.kafka.OperacionLogger;
import org.apache.kafka.clients.consumer.ConsumerConfig;
import org.apache.kafka.common.serialization.StringDeserializer;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.kafka.config.ConcurrentKafkaListenerContainerFactory;
import org.springframework.kafka.core.DefaultKafkaConsumerFactory;
import org.springframework.kafka.listener.ConsumerRecordRecoverer;
import org.springframework.kafka.listener.ContainerProperties;
import org.springframework.kafka.listener.DefaultErrorHandler;
import org.springframework.kafka.support.serializer.DeserializationException;
import org.springframework.kafka.support.serializer.ErrorHandlingDeserializer;
import org.springframework.util.backoff.FixedBackOff;

import java.util.HashMap;
import java.util.Map;

/**
 * Tópico prioridad.nombre-cambiado: 3 particiones -> concurrency 3 (un hilo por partición, mismo grupo).
 * Reintentos: fallos transitorios se reintentan 3 veces con 1 s de espera; luego se registra
 * FALLO_TRANSITORIO_AGOTADO y se avanza. JSON ilegible no se reintenta (RECHAZADO_DESERIALIZACION).
 */
@Configuration
public class KafkaConsumerConfig {

    @Value("${spring.kafka.bootstrap-servers}")
    private String bootstrapServers;

    @Value("${app.kafka.concurrency:3}")
    private int concurrency;

    @Value("${app.kafka.group.prioridad-nombre-cambiado}")
    private String grupo;

    private final OperacionLogger operacion;

    public KafkaConsumerConfig(OperacionLogger operacion) {
        this.operacion = operacion;
    }

    @Bean("prioridadFactory")
    public ConcurrentKafkaListenerContainerFactory<String, PrioridadNombreCambiadoEvent> prioridadFactory() {
        Map<String, Object> props = new HashMap<>();
        props.put(ConsumerConfig.BOOTSTRAP_SERVERS_CONFIG, bootstrapServers);
        props.put(ConsumerConfig.GROUP_ID_CONFIG, grupo);
        props.put(ConsumerConfig.AUTO_OFFSET_RESET_CONFIG, "earliest");
        props.put(ConsumerConfig.ENABLE_AUTO_COMMIT_CONFIG, false);

        DefaultKafkaConsumerFactory<String, PrioridadNombreCambiadoEvent> consumerFactory = new DefaultKafkaConsumerFactory<>(
                props,
                new StringDeserializer(),
                new ErrorHandlingDeserializer<>(new EventJsonDeserializer<>(PrioridadNombreCambiadoEvent.class)));

        ConcurrentKafkaListenerContainerFactory<String, PrioridadNombreCambiadoEvent> factory =
                new ConcurrentKafkaListenerContainerFactory<>();
        factory.setConsumerFactory(consumerFactory);
        factory.setConcurrency(concurrency);
        factory.getContainerProperties().setAckMode(ContainerProperties.AckMode.RECORD);
        factory.setCommonErrorHandler(new DefaultErrorHandler(recoverer(), new FixedBackOff(1000L, 3L)));
        return factory;
    }

    private ConsumerRecordRecoverer recoverer() {
        return (record, ex) -> {
            boolean ilegible = ex instanceof DeserializationException
                    || ex.getCause() instanceof DeserializationException;
            operacion.registrar("ERROR", grupo, record.topic(), record.partition(), record.offset(),
                    record.key() == null ? null : String.valueOf(record.key()), null,
                    ilegible ? "RECHAZADO_DESERIALIZACION" : "FALLO_TRANSITORIO_AGOTADO",
                    ilegible ? "payload" : null,
                    ex.getClass().getSimpleName());
        };
    }
}
