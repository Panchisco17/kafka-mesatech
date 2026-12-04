package cl.duoc.ms_pedidos360_catalog.controller;

import cl.duoc.ms_pedidos360_catalog.entity.Prioridad;
import cl.duoc.ms_pedidos360_catalog.service.PrioridadService;
import org.springframework.web.bind.annotation.*;

import java.util.List;

@RestController
@RequestMapping("/api")
public class PrioridadController {

    private final PrioridadService service;

    public PrioridadController(PrioridadService service) {
        this.service = service;
    }

    @GetMapping("/v1/prioridades")
    public List<Prioridad> listar() {
        return service.obtenerTodas();
    }

    /** Cuerpo: {"nombre": "Urgente"} */
    @PutMapping("/v1/prioridades/{id}")
    public Prioridad renombrar(@PathVariable Long id, @RequestBody NombreDTO dto) {
        return service.renombrar(id, dto.getNombre());
    }

    public static class NombreDTO {
        private String nombre;
        public String getNombre() { return nombre; }
        public void setNombre(String nombre) { this.nombre = nombre; }
    }
}
