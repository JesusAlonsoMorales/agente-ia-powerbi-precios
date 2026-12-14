-- Demo 3: presupuestos y facturas de EJEMPLO (ficticios) para cada cliente, de septiembre a diciembre de 2026.
-- Usa las mismas funciones que el agente (numeración y totales los calcula la base de datos)
-- y después ajusta la fecha de cada documento para que el historial sea realista.
-- Solo se ejecuta si docs.documentos está vacío (para no desordenar la numeración).
-- Por cliente: un presupuesto que luego se factura, una factura directa y un presupuesto reciente pendiente.
-- Además, un presupuesto anulado (Oficinas Norte Coworking).
-- Accesorios y conceptos libres al 21 % de IVA; resto del catálogo al 10 %.

DO $$
DECLARE
  e record; r jsonb; v_codigo text; v_fecha date;
  tags jsonb := '{}'::jsonb;
BEGIN
  IF EXISTS (SELECT 1 FROM docs.documentos) THEN
    RAISE NOTICE 'Ya hay documentos: no se cargan ejemplos.';
    RETURN;
  END IF;

  FOR e IN
    SELECT * FROM (VALUES
      -- orden, fecha, accion, cliente, lineas, notas, etiqueta
      (1,  date '2026-09-08', 'presupuesto', 'Cafetería La Plaza S.L.', '[{"producto_id":1,"cantidad":12},{"producto_id":8,"cantidad":24,"iva_pct":21},{"producto_id":9,"cantidad":30}]', 'Pedido de apertura de temporada', 'plaza_a'),
      (2,  date '2026-09-15', 'presupuesto', 'Hotel Mirador del Puerto S.A.', '[{"producto_id":3,"cantidad":40},{"producto_id":4,"cantidad":10},{"producto_id":5,"cantidad":10},{"producto_id":6,"cantidad":4,"iva_pct":21},{"descripcion":"Portes","cantidad":1,"precio_unitario":25,"iva_pct":21}]', 'Desayunos buffet', 'hotel_a'),
      (3,  date '2026-09-22', 'factura',     'Restaurante El Olivo', '[{"producto_id":1,"cantidad":8},{"producto_id":10,"cantidad":20},{"producto_id":9,"cantidad":20}]', NULL, NULL),
      (4,  date '2026-09-29', 'presupuesto', 'Oficinas Norte Coworking S.L.', '[{"producto_id":3,"cantidad":30},{"producto_id":4,"cantidad":6},{"producto_id":8,"cantidad":20,"iva_pct":21},{"descripcion":"Mantenimiento cafetera (trimestral)","cantidad":1,"precio_unitario":45,"iva_pct":21}]', 'Servicio office', 'cowork_a'),
      (5,  date '2026-10-02', 'facturar',    NULL, NULL, NULL, 'plaza_a'),
      (6,  date '2026-10-06', 'presupuesto', 'Panadería Hermanos Ruiz', '[{"producto_id":2,"cantidad":40,"descuento_pct":5},{"producto_id":9,"cantidad":50,"descuento_pct":5},{"producto_id":10,"cantidad":30,"descuento_pct":5}]', 'Descuento cliente habitual 5 %', 'ruiz_a'),
      (7,  date '2026-10-09', 'facturar',    NULL, NULL, NULL, 'hotel_a'),
      (8,  date '2026-10-14', 'factura',     'Cafetería La Plaza S.L.', '[{"producto_id":1,"cantidad":10},{"producto_id":2,"cantidad":12}]', 'Reposición', NULL),
      (9,  date '2026-10-20', 'presupuesto', 'Librería Café Página 9', '[{"producto_id":1,"cantidad":6},{"producto_id":7,"cantidad":1,"iva_pct":21},{"producto_id":5,"cantidad":8},{"producto_id":8,"cantidad":12,"iva_pct":21}]', 'Rincón café de la librería', 'libreria_a'),
      (10, date '2026-10-23', 'facturar',    NULL, NULL, NULL, 'cowork_a'),
      (11, date '2026-10-28', 'presupuesto', 'Restaurante El Olivo', '[{"producto_id":1,"cantidad":10},{"producto_id":6,"cantidad":2,"iva_pct":21},{"producto_id":10,"cantidad":25}]', 'Menú de Navidad', 'olivo_a'),
      (12, date '2026-11-03', 'facturar',    NULL, NULL, NULL, 'ruiz_a'),
      (13, date '2026-11-06', 'factura',     'Hotel Mirador del Puerto S.A.', '[{"producto_id":3,"cantidad":60},{"producto_id":4,"cantidad":12},{"descripcion":"Portes","cantidad":1,"precio_unitario":25,"iva_pct":21}]', 'Reposición mensual', NULL),
      (14, date '2026-11-10', 'presupuesto', 'Oficinas Norte Coworking S.L.', '[{"producto_id":6,"cantidad":3,"iva_pct":21},{"producto_id":7,"cantidad":2,"iva_pct":21}]', 'Ampliación de equipos (descartado por el cliente)', 'cowork_anulado'),
      (15, date '2026-11-13', 'facturar',    NULL, NULL, NULL, 'libreria_a'),
      (16, date '2026-11-18', 'factura',     'Panadería Hermanos Ruiz', '[{"producto_id":2,"cantidad":30},{"producto_id":9,"cantidad":40}]', NULL, NULL),
      (17, date '2026-11-20', 'facturar',    NULL, NULL, NULL, 'olivo_a'),
      (18, date '2026-11-24', 'factura',     'Oficinas Norte Coworking S.L.', '[{"producto_id":3,"cantidad":35},{"producto_id":5,"cantidad":6},{"descripcion":"Mantenimiento cafetera (trimestral)","cantidad":1,"precio_unitario":45,"iva_pct":21}]', 'Servicio office noviembre', NULL),
      (19, date '2026-11-27', 'factura',     'Librería Café Página 9', '[{"producto_id":1,"cantidad":5},{"producto_id":10,"cantidad":15},{"producto_id":9,"cantidad":15}]', 'Campaña Black Friday', NULL),
      (20, date '2026-12-01', 'presupuesto', 'Cafetería La Plaza S.L.', '[{"producto_id":1,"cantidad":15},{"producto_id":10,"cantidad":40},{"producto_id":8,"cantidad":12,"iva_pct":21}]', 'Pedido Navidad', NULL),
      (21, date '2026-12-02', 'presupuesto', 'Hotel Mirador del Puerto S.A.', '[{"producto_id":3,"cantidad":80,"descuento_pct":8},{"producto_id":5,"cantidad":20,"descuento_pct":8},{"descripcion":"Portes","cantidad":1,"precio_unitario":25,"iva_pct":21}]', 'Temporada de invierno, descuento por volumen', NULL),
      (22, date '2026-12-03', 'presupuesto', 'Restaurante El Olivo', '[{"producto_id":1,"cantidad":12},{"producto_id":9,"cantidad":30}]', NULL, NULL),
      (23, date '2026-12-04', 'presupuesto', 'Panadería Hermanos Ruiz', '[{"producto_id":2,"cantidad":50,"descuento_pct":5},{"producto_id":10,"cantidad":60,"descuento_pct":5}]', 'Campaña de Reyes', NULL),
      (24, date '2026-12-07', 'presupuesto', 'Oficinas Norte Coworking S.L.', '[{"producto_id":3,"cantidad":40},{"producto_id":4,"cantidad":8},{"descripcion":"Mantenimiento cafetera (trimestral)","cantidad":1,"precio_unitario":45,"iva_pct":21}]', 'Servicio office primer trimestre 2027', NULL),
      (25, date '2026-12-09', 'presupuesto', 'Librería Café Página 9', '[{"producto_id":1,"cantidad":8},{"producto_id":6,"cantidad":1,"iva_pct":21},{"producto_id":5,"cantidad":10}]', NULL, NULL)
    ) AS t(orden, fecha, accion, cliente, lineas, notas, etiqueta)
    ORDER BY orden
  LOOP
    IF e.accion = 'presupuesto' THEN
      r := docs.crear_presupuesto(e.cliente, e.lineas::jsonb, e.notas);
    ELSIF e.accion = 'factura' THEN
      r := docs.crear_factura(e.cliente, e.lineas::jsonb, e.notas);
    ELSE
      r := docs.facturar_presupuesto(tags->>e.etiqueta);
    END IF;
    v_codigo := r->>'codigo';
    UPDATE docs.documentos SET fecha = e.fecha, fecha_limite = e.fecha + 30 WHERE codigo = v_codigo;
    IF e.accion <> 'facturar' AND e.etiqueta IS NOT NULL THEN
      tags := tags || jsonb_build_object(e.etiqueta, v_codigo);
    END IF;
  END LOOP;

  UPDATE docs.documentos SET estado = 'anulado' WHERE codigo = tags->>'cowork_anulado';
END $$;

SELECT tipo, estado, count(*) AS documentos, sum(total) AS total FROM docs.documentos GROUP BY 1, 2 ORDER BY 1, 2;
