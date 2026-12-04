package cl.duoc.ms_pedidos360_catalog.config;

import cl.duoc.ms_pedidos360_catalog.entity.Prioridad;
import cl.duoc.ms_pedidos360_catalog.repository.PrioridadRepository;
import org.springframework.boot.ApplicationArguments;
import org.springframework.boot.ApplicationRunner;
import org.springframework.stereotype.Component;

/** Crea ALTA, MEDIA y BAJA la primera vez que arranca el servicio (tabla vacía). */
@Component
public class PrioridadSeeder implements ApplicationRunner {

    private final PrioridadRepository repository;

    public PrioridadSeeder(PrioridadRepository repository) {
        this.repository = repository;
    }

    @Override
    public void run(ApplicationArguments args) {
        if (repository.count() == 0) {
            for (String nombre : new String[]{"ALTA", "MEDIA", "BAJA"}) {
                Prioridad p = new Prioridad();
                p.setNombre(nombre);
                repository.save(p);
            }
        }
    }
}
