package cl.duoc.ms_pedidos360_catalog.entity;

import jakarta.persistence.*;
import lombok.Data;

import java.time.LocalDateTime;

/** Resultado del consumo de prioridad.nombre-cambiado (RDS Catálogo). */
@Entity
@Table(name = "revision_prioridad")
@Data
public class RevisionPrioridad {

    @Id
    @GeneratedValue(strategy = GenerationType.IDENTITY)
    private Long id;

    @Column(name = "event_id", nullable = false, unique = true, length = 36)
    private String eventId;

    @Column(name = "prioridad_id", nullable = false)
    private Long prioridadId;

    @Column(name = "nombre_anterior", nullable = false, length = 30)
    private String nombreAnterior;

    @Column(name = "nombre_nuevo", nullable = false, length = 30)
    private String nombreNuevo;

    /** REQUIERE_REVISION (cambio real de nombre) o CORRECCION_DE_FORMATO (solo mayúsculas o espacios). */
    @Column(nullable = false, length = 24)
    private String resultado;

    @Column(name = "fecha_evento", nullable = false, length = 40)
    private String fechaEvento;

    @Column(name = "fecha_registro", nullable = false)
    private LocalDateTime fechaRegistro = LocalDateTime.now();
}
