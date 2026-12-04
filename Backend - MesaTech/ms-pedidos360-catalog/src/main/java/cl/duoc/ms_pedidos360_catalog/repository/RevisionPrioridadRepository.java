package cl.duoc.ms_pedidos360_catalog.repository;

import cl.duoc.ms_pedidos360_catalog.entity.RevisionPrioridad;
import org.springframework.data.jpa.repository.JpaRepository;

public interface RevisionPrioridadRepository extends JpaRepository<RevisionPrioridad, Long> {
    boolean existsByEventId(String eventId);
}
