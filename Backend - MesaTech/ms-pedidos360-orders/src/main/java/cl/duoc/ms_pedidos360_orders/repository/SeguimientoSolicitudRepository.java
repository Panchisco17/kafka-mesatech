package cl.duoc.ms_pedidos360_orders.repository;

import cl.duoc.ms_pedidos360_orders.model.SeguimientoSolicitud;
import org.springframework.data.jpa.repository.JpaRepository;

public interface SeguimientoSolicitudRepository extends JpaRepository<SeguimientoSolicitud, Long> {
    boolean existsByEventId(String eventId);
}
