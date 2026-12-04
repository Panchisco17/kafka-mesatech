package cl.duoc.ms_pedidos360_catalog.entity;

import jakarta.persistence.*;
import lombok.Data;

/** Prioridades que maneja el catálogo (ALTA, MEDIA, BAJA al inicio). */
@Entity
@Data
public class Prioridad {

    @Id
    @GeneratedValue(strategy = GenerationType.IDENTITY)
    private Long id;

    @Column(nullable = false, length = 30)
    private String nombre;
}
