package cl.duoc.ms_pedidos360_orders.model;

import jakarta.persistence.*;
import lombok.Data;

import java.time.LocalDateTime;

/** Resultado del consumo de solicitud.creada (RDS Solicitudes). */
@Entity
@Table(name = "seguimiento_solicitud")
@Data
public class SeguimientoSolicitud {

    @Id
    @GeneratedValue(strategy = GenerationType.IDENTITY)
    private Long id;

    @Column(name = "event_id", nullable = false, unique = true, length = 36)
    private String eventId;

    @Column(name = "solicitud_id", nullable = false)
    private Long solicitudId;

    @Column(nullable = false, length = 10)
    private String prioridad;

    /** PREFERENTE (prioridad ALTA) o NORMAL (las demás). */
    @Column(nullable = false, length = 12)
    private String atencion;

    @Column(name = "fecha_evento", nullable = false, length = 40)
    private String fechaEvento;

    @Column(name = "fecha_registro", nullable = false)
    private LocalDateTime fechaRegistro = LocalDateTime.now();
}
