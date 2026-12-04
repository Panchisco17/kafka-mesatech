package cl.duoc.ms_pedidos360_orders.repository;

import cl.duoc.ms_pedidos360_orders.model.HistorialEstado;
import org.springframework.data.jpa.repository.JpaRepository;

public interface HistorialEstadoRepository extends JpaRepository<HistorialEstado, Long> {
    boolean existsByEventId(String eventId);
}
