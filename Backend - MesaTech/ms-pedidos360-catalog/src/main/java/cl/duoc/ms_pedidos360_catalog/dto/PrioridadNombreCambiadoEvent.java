package cl.duoc.ms_pedidos360_catalog.dto;

import jakarta.validation.constraints.*;
import lombok.Data;

/**
 * Contrato del tópico prioridad.nombre-cambiado.
 * Key del mensaje: prioridadId (los cambios de una misma prioridad van a la misma partición, en orden).
 */
@Data
public class PrioridadNombreCambiadoEvent {

    @NotBlank(message = "eventId es obligatorio")
    @Pattern(regexp = "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$",
            message = "eventId debe ser un UUID")
    private String eventId;

    @NotBlank(message = "fechaEvento es obligatoria")
    @Pattern(regexp = "^\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}(\\.\\d{1,9})?Z$",
            message = "fechaEvento debe estar en ISO-8601 UTC (ej. 2026-12-03T21:30:00Z)")
    private String fechaEvento;

    @NotNull(message = "prioridadId es obligatorio")
    @Positive(message = "prioridadId debe ser mayor que 0")
    private Long prioridadId;

    // Se admiten letras (con tildes), dígitos, espacios, guion y guion bajo: así una corrección de
    // formato (mayúsculas o espacios) sigue siendo un evento válido.
    @NotBlank(message = "nombreAnterior es obligatorio")
    @Size(max = 30, message = "nombreAnterior admite como máximo 30 caracteres")
    @Pattern(regexp = "^[\\p{L}0-9 _-]*$", message = "nombreAnterior solo admite letras, dígitos, espacios, guion y guion bajo")
    private String nombreAnterior;

    @NotBlank(message = "nombreNuevo es obligatorio")
    @Size(max = 30, message = "nombreNuevo admite como máximo 30 caracteres")
    @Pattern(regexp = "^[\\p{L}0-9 _-]*$", message = "nombreNuevo solo admite letras, dígitos, espacios, guion y guion bajo")
    private String nombreNuevo;
}
