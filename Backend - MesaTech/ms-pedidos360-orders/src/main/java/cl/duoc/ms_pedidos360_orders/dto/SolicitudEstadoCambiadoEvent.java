package cl.duoc.ms_pedidos360_orders.dto;

import jakarta.validation.constraints.*;
import lombok.Data;

/**
 * Contrato del tópico solicitud.estado-cambiado.
 * Key del mensaje: solicitudId.
 */
@Data
public class SolicitudEstadoCambiadoEvent {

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

    @NotBlank(message = "estadoAnterior es obligatorio")
    @Pattern(regexp = "^(CREADA|ASIGNADA|EN_PROCESO|RESUELTA|CERRADA)$",
            message = "estadoAnterior debe ser CREADA, ASIGNADA, EN_PROCESO, RESUELTA o CERRADA")
    private String estadoAnterior;

    @NotBlank(message = "estadoNuevo es obligatorio")
    @Pattern(regexp = "^(CREADA|ASIGNADA|EN_PROCESO|RESUELTA|CERRADA)$",
            message = "estadoNuevo debe ser CREADA, ASIGNADA, EN_PROCESO, RESUELTA o CERRADA")
    private String estadoNuevo;
}
