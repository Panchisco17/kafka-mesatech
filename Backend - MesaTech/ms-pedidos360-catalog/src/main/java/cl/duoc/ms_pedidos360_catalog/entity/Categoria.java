package cl.duoc.ms_pedidos360_catalog.entity;

import jakarta.persistence.*;
import lombok.Data;

@Entity
@Data
public class Categoria {
    @Id
    @GeneratedValue(strategy = GenerationType.IDENTITY)
    private Long id;
    private String nombre;

    /** Prioridad de la categoría (Baja, Media o Alta), tal como la envía el formulario de React. */
    private String prioridad;
}