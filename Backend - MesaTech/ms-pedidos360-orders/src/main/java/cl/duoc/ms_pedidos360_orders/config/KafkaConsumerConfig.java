package cl.duoc.ms_pedidos360_orders.config;

import cl.duoc.ms_pedidos360_orders.dto.SolicitudCreadaEvent;
import cl.duoc.ms_pedidos360_orders.dto.SolicitudEstadoCambiadoEvent;
import cl.duoc.ms_pedidos360_orders.kafka.EventJsonDeserializer;
import cl.duoc.ms_pedidos360_orders.kafka.OperacionLogger;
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
 * Un contenedor por tópico. Cada tópico tiene 3 particiones, por eso concurrency = 3:
 * tres hilos consumidores, uno por partición, dentro del mismo grupo.
 *
 * Reintentos: fallos transitorios (p. ej. RDS caído) se reintentan 3 veces con 1 s de espera
 * (FixedBackOff); si se agotan, se registra FALLO_TRANSITORIO_AGOTADO y se avanza al siguiente evento.
 * Datos inválidos (JSON ilegible) no se reintentan: se registran como RECHAZADO_DESERIALIZACION.
 */
@Configuration
public class KafkaConsumerConfig {

    @Value("${spring.kafka.bootstrap-servers}")
    private String bootstrapServers;

    @Value("${app.kafka.concurrency:3}")
    private int concurrency;

    @Value("${app.kafka.group.solicitud-creada}")
    private String grupoCreada;

    @Value("${app.kafka.group.solicitud-estado-cambiado}")
    private String grupoEstado;

    private final OperacionLogger operacion;

    public KafkaConsumerConfig(OperacionLogger operacion) {
        this.operacion = operacion;
    }

    @Bean("solicitudCreadaFactory")
    public ConcurrentKafkaListenerContainerFactory<String, SolicitudCreadaEvent> solicitudCreadaFactory() {
        return crearFactory(SolicitudCreadaEvent.class, grupoCreada);
    }

    @Bean("solicitudEstadoFactory")
    public ConcurrentKafkaListenerContainerFactory<String, SolicitudEstadoCambiadoEvent> solicitudEstadoFactory() {
        return crearFactory(SolicitudEstadoCambiadoEvent.class, grupoEstado);
    }

    private <T> ConcurrentKafkaListenerContainerFactory<String, T> crearFactory(Class<T> tipo, String grupo) {
        Map<String, Object> props = new HashMap<>();
        props.put(ConsumerConfig.BOOTSTRAP_SERVERS_CONFIG, bootstrapServers);
        props.put(ConsumerConfig.GROUP_ID_CONFIG, grupo);
        props.put(ConsumerConfig.AUTO_OFFSET_RESET_CONFIG, "earliest");
        props.put(ConsumerConfig.ENABLE_AUTO_COMMIT_CONFIG, false);

        DefaultKafkaConsumerFactory<String, T> consumerFactory = new DefaultKafkaConsumerFactory<>(
                props,
                new StringDeserializer(),
                new ErrorHandlingDeserializer<>(new EventJsonDeserializer<>(tipo)));

        ConcurrentKafkaListenerContainerFactory<String, T> factory = new ConcurrentKafkaListenerContainerFactory<>();
        factory.setConsumerFactory(consumerFactory);
        factory.setConcurrency(concurrency);
        // El offset se confirma registro a registro, después de que el listener terminó (y guardó en RDS)
        factory.getContainerProperties().setAckMode(ContainerProperties.AckMode.RECORD);
        factory.setCommonErrorHandler(new DefaultErrorHandler(recoverer(grupo), new FixedBackOff(1000L, 3L)));
        return factory;
    }

    private ConsumerRecordRecoverer recoverer(String grupo) {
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
