package cl.duoc.ms_pedidos360_orders.dto;

import jakarta.validation.constraints.*;
import lombok.Data;

/**
 * Contrato del tópico solicitud.creada.
 * Key del mensaje: solicitudId (todos los eventos de una misma solicitud van a la misma partición).
 */
@Data
public class SolicitudCreadaEvent {

    @NotBlank(message = "eventId es obligatorio")
    @Pattern(regexp = "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$",
            message = "eventId debe ser un UUID")
    private String eventId;

    @NotBlank(message = "fechaEvento es obligatoria")
    @Pattern(regexp = "^\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}(\\.\\d{1,9})?Z$",
            message = "fechaEvento debe estar en ISO-8601 UTC (ej. 2026-12-03T21:30:00Z)")
    private String fechaEvento;

    @NotNull(message = "solicitudId es obligatorio")
    @Positive(message = "solicitudId debe ser mayor que 0")
    private Long solicitudId;

    @NotBlank(message = "categoria es obligatoria")
    @Size(max = 100, message = "categoria admite como máximo 100 caracteres")
    private String categoria;

    @NotBlank(message = "prioridad es obligatoria")
    @Pattern(regexp = "^(ALTA|MEDIA|BAJA)$", message = "prioridad debe ser ALTA, MEDIA o BAJA")
    private String prioridad;

    @NotBlank(message = "usuarioSolicitante es obligatorio")
    @Size(max = 150, message = "usuarioSolicitante admite como máximo 150 caracteres")
    private String usuarioSolicitante;
}
