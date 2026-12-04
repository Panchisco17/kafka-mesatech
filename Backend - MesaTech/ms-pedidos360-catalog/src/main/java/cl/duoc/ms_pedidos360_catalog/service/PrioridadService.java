package cl.duoc.ms_pedidos360_catalog.service;

import cl.duoc.ms_pedidos360_catalog.dto.PrioridadNombreCambiadoEvent;
import cl.duoc.ms_pedidos360_catalog.entity.Prioridad;
import cl.duoc.ms_pedidos360_catalog.entity.RevisionPrioridad;
import cl.duoc.ms_pedidos360_catalog.publisher.PrioridadKafkaPublisher;
import cl.duoc.ms_pedidos360_catalog.repository.PrioridadRepository;
import cl.duoc.ms_pedidos360_catalog.repository.RevisionPrioridadRepository;
import org.springframework.http.HttpStatus;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.server.ResponseStatusException;

import java.util.List;

@Service
public class PrioridadService {

    private final PrioridadRepository repository;
    private final RevisionPrioridadRepository revisionRepository;
    private final PrioridadKafkaPublisher publisher;

    public PrioridadService(PrioridadRepository repository, RevisionPrioridadRepository revisionRepository,
                            PrioridadKafkaPublisher publisher) {
        this.repository = repository;
        this.revisionRepository = revisionRepository;
        this.publisher = publisher;
    }

    public List<Prioridad> obtenerTodas() {
        return repository.findAll();
    }

    /** Operación de negocio: renombra la prioridad y, si se guardó, origina el evento Kafka. */
    public Prioridad renombrar(Long id, String nombreNuevo) {
        if (nombreNuevo == null) {
            throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "El nombre es obligatorio");
        }
        Prioridad prioridad = repository.findById(id).orElseThrow(() ->
                new ResponseStatusException(HttpStatus.NOT_FOUND, "Prioridad no encontrada"));
        String anterior = prioridad.getNombre();
        prioridad.setNombre(nombreNuevo);
        Prioridad guardada = repository.save(prioridad);
        publisher.publicarNombreCambiado(guardada.getId(), anterior, nombreNuevo);
        return guardada;
    }

    /**
     * Regla del consumidor: si el nombre nuevo solo difiere en mayúsculas o espacios del anterior,
     * es una corrección de formato; cualquier otro cambio requiere revisión del catálogo.
     */
    @Transactional
    public String registrarRevision(PrioridadNombreCambiadoEvent e) {
        if (revisionRepository.existsByEventId(e.getEventId())) {
            return "DUPLICADO_IGNORADO";
        }
        RevisionPrioridad r = new RevisionPrioridad();
        r.setEventId(e.getEventId());
        r.setPrioridadId(e.getPrioridadId());
        r.setNombreAnterior(e.getNombreAnterior());
        r.setNombreNuevo(e.getNombreNuevo());
        r.setResultado(normalizar(e.getNombreAnterior()).equals(normalizar(e.getNombreNuevo()))
                ? "CORRECCION_DE_FORMATO" : "REQUIERE_REVISION");
        r.setFechaEvento(e.getFechaEvento());
        revisionRepository.save(r);
        return r.getResultado();
    }

    private static String normalizar(String texto) {
        return texto.replaceAll("\\s+", "").toLowerCase();
    }
}
