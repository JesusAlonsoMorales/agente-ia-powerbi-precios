-- Datos SINTÉTICOS para la demo 1 (informe semanal de ventas).
-- Tienda ficticia "Café & Co" (no existe). Sin datos personales.
-- Incluye ventas FUTURAS hasta 2028-12-31: los informes filtran por current_date, pero en Power BI conviene filtrar fecha <= hoy.
-- Fechas: desde hace 2 años hasta el 31/12/2028 (incluye fechas futuras a propósito).
-- Reproducible: setseed fija la aleatoriedad. Re-ejecutable: borra y recrea el esquema "demo".

DROP SCHEMA IF EXISTS demo CASCADE;
CREATE SCHEMA demo;
SET search_path = demo;
SELECT setseed(0.42);

CREATE TABLE productos (
  producto_id   int PRIMARY KEY,
  nombre        text NOT NULL,
  categoria     text NOT NULL,
  precio        numeric(10,2) NOT NULL,
  coste         numeric(10,2) NOT NULL,
  peso_demanda  numeric NOT NULL   -- popularidad relativa
);

INSERT INTO productos VALUES
 (1,'Café en grano 1 kg','Café',18.90,9.10,3.0),
 (2,'Café molido 250 g','Café',5.90,2.60,4.0),
 (3,'Cápsulas x20','Café',6.50,2.90,5.0),
 (4,'Té verde 100 g','Té',7.20,3.10,1.5),
 (5,'Té chai 100 g','Té',7.90,3.40,1.2),
 (6,'Cafetera italiana','Accesorios',29.00,14.00,0.6),
 (7,'Molinillo manual','Accesorios',39.00,19.50,0.4),
 (8,'Taza cerámica','Accesorios',9.50,3.80,1.0),
 (9,'Galletas artesanas','Alimentación',4.50,1.90,2.0),
 (10,'Chocolate 70 %','Alimentación',3.90,1.60,2.2);

CREATE TABLE canales (canal_id int PRIMARY KEY, canal text NOT NULL, peso numeric NOT NULL);
INSERT INTO canales VALUES (1,'Tienda online',0.55),(2,'Tienda física Madrid',0.30),(3,'Marketplace',0.15);

CREATE TABLE regiones (region_id int PRIMARY KEY, region text NOT NULL, peso numeric NOT NULL);
INSERT INTO regiones VALUES
 (1,'Madrid',0.30),(2,'Cataluña',0.22),(3,'Andalucía',0.16),(4,'C. Valenciana',0.13),(5,'País Vasco',0.08),(6,'Resto',0.11);

-- Nota: "WHERE p.k > 0" correlaciona las subconsultas con cada fila; sin ello PostgreSQL
-- las evaluaría una sola vez (InitPlan) y todas las ventas tendrían el mismo producto.
-- Pedidos diarios con tendencia (+15 %/año), estacionalidad (pico en noviembre-diciembre,
-- valle en agosto) y patrón semanal (más en lunes y domingo online).
CREATE TABLE ventas (
  venta_id        bigserial PRIMARY KEY,
  fecha           date NOT NULL,
  producto_id     int NOT NULL REFERENCES productos,
  canal_id        int NOT NULL REFERENCES canales,
  region_id       int NOT NULL REFERENCES regiones,
  unidades        int NOT NULL CHECK (unidades > 0),
  precio_unitario numeric(10,2) NOT NULL,
  descuento_pct   numeric(4,2) NOT NULL DEFAULT 0,
  importe_neto    numeric(12,2) GENERATED ALWAYS AS (round(unidades * precio_unitario * (1 - descuento_pct), 2)) STORED
);

WITH dias AS (
  SELECT d::date AS fecha,
         (d::date - (current_date - 730)) / 365.0 AS anios,
         extract(month FROM d) AS mes,
         extract(isodow FROM d) AS dow
  FROM generate_series(current_date - 730, DATE '2028-12-31', interval '1 day') d   -- hasta 2028: la demo siempre tiene datos "actuales"
), n_pedidos AS (
  SELECT fecha, mes,
         greatest(5, round(
           40 * (1 + 0.15 * anios)
              * CASE WHEN mes IN (11,12) THEN 1.45 WHEN mes = 8 THEN 0.70 WHEN mes IN (1,2) THEN 0.85 ELSE 1 END
              * CASE dow WHEN 1 THEN 1.15 WHEN 7 THEN 1.10 WHEN 6 THEN 0.85 ELSE 1 END
              * (0.85 + random() * 0.30)
         ))::int AS n
  FROM dias
), pedidos AS (
  SELECT fecha, mes, generate_series(1, n) AS k FROM n_pedidos
), elegido AS (
  SELECT p.fecha, p.mes,
         (SELECT producto_id FROM productos WHERE p.k > 0 ORDER BY -ln(1 - random()) / peso_demanda LIMIT 1) AS producto_id,
         (SELECT canal_id FROM canales WHERE p.k > 0 ORDER BY -ln(1 - random()) / peso LIMIT 1) AS canal_id,
         (SELECT region_id FROM regiones WHERE p.k > 0 ORDER BY -ln(1 - random()) / peso LIMIT 1) AS region_id,
         1 + floor(random() * random() * 4)::int AS unidades,
         random() AS r
  FROM pedidos p
)
INSERT INTO ventas (fecha, producto_id, canal_id, region_id, unidades, precio_unitario, descuento_pct)
SELECT e.fecha, e.producto_id, e.canal_id, e.region_id, e.unidades, pr.precio,
       CASE WHEN e.mes = 11 AND e.r < 0.35 THEN 0.20   -- Black Friday
            WHEN e.r < 0.08 THEN 0.10
            ELSE 0 END
FROM elegido e JOIN productos pr USING (producto_id);

-- Anomalía plantada para que la demo de alertas tenga algo que detectar:
-- hace 3 semanas, el marketplace cae ~70 % durante 4 días (incidencia ficticia).
DELETE FROM ventas
WHERE canal_id = 3
  AND fecha BETWEEN current_date - 21 AND current_date - 18
  AND random() < 0.7;

CREATE INDEX ON ventas (fecha);
CREATE INDEX ON ventas (producto_id);

-- Vista lista para el informe semanal (semana ISO, lunes a domingo).
CREATE VIEW v_ventas_semanales AS
SELECT date_trunc('week', v.fecha)::date AS semana,
       c.canal, p.categoria,
       count(*)                                   AS pedidos,
       sum(v.unidades)                            AS unidades,
       sum(v.importe_neto)                        AS ventas_netas,
       sum(v.importe_neto - v.unidades * p.coste) AS margen_bruto
FROM ventas v
JOIN productos p USING (producto_id)
JOIN canales  c USING (canal_id)
GROUP BY 1, 2, 3;

-- Usuario de solo lectura para n8n y el futuro agente SQL (demo 3).
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'lector') THEN
    CREATE ROLE lector LOGIN PASSWORD 'CAMBIAR_lector';  -- cambiar tras cargar: ALTER ROLE lector PASSWORD '...'
  END IF;
END $$;
GRANT USAGE ON SCHEMA demo TO lector;
GRANT SELECT ON ALL TABLES IN SCHEMA demo TO lector;

-- Comprobaciones rápidas
SELECT 'ventas' AS tabla, count(*) AS filas, min(fecha) AS desde, max(fecha) AS hasta FROM ventas;
SELECT semana, round(sum(ventas_netas)) AS ventas FROM v_ventas_semanales WHERE semana <= current_date GROUP BY 1 ORDER BY 1 DESC LIMIT 4;

-- Permisos del rol del agente (demo 3), para que regenerar las ventas no se los quite.
DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'agente') THEN
    GRANT USAGE ON SCHEMA demo TO agente;
    GRANT SELECT ON ALL TABLES IN SCHEMA demo TO agente;
  END IF;
END $$;
