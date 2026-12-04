package cl.duoc.ms_pedidos360_orders.model;

import jakarta.persistence.*;
import lombok.Data;

import java.time.LocalDateTime;

/** Resultado del consumo de solicitud.estado-cambiado (RDS Solicitudes). */
@Entity
@Table(name = "historial_estado")
@Data
public class HistorialEstado {

    @Id
    @GeneratedValue(strategy = GenerationType.IDENTITY)
    private Long id;

    @Column(name = "event_id", nullable = false, unique = true, length = 36)
    private String eventId;

    @Column(name = "solicitud_id", nullable = false)
    private Long solicitudId;

    @Column(name = "estado_anterior", nullable = false, length = 20)
    private String estadoAnterior;

    @Column(name = "estado_nuevo", nullable = false, length = 20)
    private String estadoNuevo;

    /** SALIO_DE_ATENCION (RESUELTA o CERRADA) o CONTINUA_EN_SEGUIMIENTO (los demás cambios). */
    @Column(nullable = false, length = 24)
    private String resultado;

    @Column(name = "fecha_evento", nullable = false, length = 40)
    private String fechaEvento;

    @Column(name = "fecha_registro", nullable = false)
    private LocalDateTime fechaRegistro = LocalDateTime.now();
}
