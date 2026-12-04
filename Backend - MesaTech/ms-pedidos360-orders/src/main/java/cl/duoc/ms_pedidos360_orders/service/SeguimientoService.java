package cl.duoc.ms_pedidos360_orders.service;

import cl.duoc.ms_pedidos360_orders.dto.SolicitudCreadaEvent;
import cl.duoc.ms_pedidos360_orders.dto.SolicitudEstadoCambiadoEvent;
import cl.duoc.ms_pedidos360_orders.model.HistorialEstado;
import cl.duoc.ms_pedidos360_orders.model.SeguimientoSolicitud;
import cl.duoc.ms_pedidos360_orders.repository.HistorialEstadoRepository;
import cl.duoc.ms_pedidos360_orders.repository.SeguimientoSolicitudRepository;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

/** Reglas de negocio aplicadas por los consumidores Kafka de Solicitudes. */
@Service
public class SeguimientoService {

    private final SeguimientoSolicitudRepository seguimientoRepo;
    private final HistorialEstadoRepository historialRepo;

    public SeguimientoService(SeguimientoSolicitudRepository seguimientoRepo, HistorialEstadoRepository historialRepo) {
        this.seguimientoRepo = seguimientoRepo;
        this.historialRepo = historialRepo;
    }

    /** Prioridad ALTA -> atención preferente; las demás solicitudes válidas -> atención normal. */
    @Transactional
    public String registrarCreacion(SolicitudCreadaEvent e) {
        if (seguimientoRepo.existsByEventId(e.getEventId())) {
            return "DUPLICADO_IGNORADO";
        }
        SeguimientoSolicitud s = new SeguimientoSolicitud();
        s.setEventId(e.getEventId());
        s.setSolicitudId(e.getSolicitudId());
        s.setPrioridad(e.getPrioridad());
        s.setAtencion("ALTA".equals(e.getPrioridad()) ? "PREFERENTE" : "NORMAL");
        s.setFechaEvento(e.getFechaEvento());
        seguimientoRepo.save(s);
        return "ATENCION_" + s.getAtencion();
    }

    /** RESUELTA o CERRADA -> sale de atención; cualquier otro cambio válido -> continúa en seguimiento. */
    @Transactional
    public String registrarCambioEstado(SolicitudEstadoCambiadoEvent e) {
        if (historialRepo.existsByEventId(e.getEventId())) {
            return "DUPLICADO_IGNORADO";
        }
        HistorialEstado h = new HistorialEstado();
        h.setEventId(e.getEventId());
        h.setSolicitudId(e.getSolicitudId());
        h.setEstadoAnterior(e.getEstadoAnterior());
        h.setEstadoNuevo(e.getEstadoNuevo());
        boolean sale = "RESUELTA".equals(e.getEstadoNuevo()) || "CERRADA".equals(e.getEstadoNuevo());
        h.setResultado(sale ? "SALIO_DE_ATENCION" : "CONTINUA_EN_SEGUIMIENTO");
        h.setFechaEvento(e.getFechaEvento());
        historialRepo.save(h);
        return h.getResultado();
    }
}
