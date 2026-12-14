-- Proyecto Júpiter: copia de solo lectura de los datos de precios y medidas del informe de Power BI en SQL.
-- Los CSV los deja powerbi\copiar_datos.ps1 en n8n-local\powerbi\datos, montado en el contenedor como /datos_jupiter (:ro).
-- Nada de esto escribe en Google Drive ni toca el .pbix.

CREATE SCHEMA IF NOT EXISTS precios;

CREATE TABLE IF NOT EXISTS precios.supermercados (id text PRIMARY KEY, nombre text, cadena text);
CREATE TABLE IF NOT EXISTS precios.categorias   (id int PRIMARY KEY, nombre text);
CREATE TABLE IF NOT EXISTS precios.productos    (clave text PRIMARY KEY, nombre text, periodo text, marca_propia text);
CREATE TABLE IF NOT EXISTS precios.precios (
  clave text, id_supermercado text, id_categoria int, fecha date, scrapeo text,
  precio numeric, precio_referencia numeric, unidad_referencia text, en_comparacion boolean,
  unidad_base text  -- como la columna calculada Unidad_base del modelo: kg, l o ud con precio de referencia > 0
);
CREATE INDEX IF NOT EXISTS precios_scrapeo_idx ON precios.precios (scrapeo, id_supermercado);
CREATE TABLE IF NOT EXISTS precios.cesta (
  tipo text, pasillo text, unidad text, id_supermercado text,
  precio_tipica numeric, precio_marca_blanca numeric, precio_minimo numeric
);
CREATE TABLE IF NOT EXISTS precios.cargas (id serial PRIMARY KEY, cargado timestamptz DEFAULT now(), firma text, filas jsonb);
ALTER TABLE precios.cargas ADD COLUMN IF NOT EXISTS resumen jsonb;  -- foto de las medidas de cada carga, para las alertas
-- Eat&Go: solo se guarda la mezcla AGREGADA de compras por categoría y unidad (nunca compras ni clientes individuales).
CREATE TABLE IF NOT EXISTS precios.eatgo_mix (id_categoria int, unidad_base text, productos int, compras int);
CREATE TABLE IF NOT EXISTS precios.eatgo_info (compras int, productos int, productos_identificados int, clientes int, desde date, hasta date);

-- Huella de los archivos (tamaño + fecha de modificación): si no cambia, no se recarga ni se envía nada.
CREATE OR REPLACE FUNCTION precios.firma_archivos() RETURNS text
LANGUAGE sql SECURITY DEFINER SET search_path = precios, pg_catalog AS $$
  SELECT string_agg(f || ':' || (pg_stat_file('/datos_jupiter/' || f)).size || ':' ||
                    (pg_stat_file('/datos_jupiter/' || f)).modification, '|' ORDER BY f)
  FROM unnest(ARRAY['fact_precios.csv','dim_producto.csv','dim_categoria_principal.csv',
                    'dim_supermercado.csv','cesta_precios.csv','df_compras_100000.csv']) AS f;
$$;

CREATE OR REPLACE FUNCTION precios.recargar(forzar boolean DEFAULT false) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = precios, pg_catalog AS $$
DECLARE v_firma text := precios.firma_archivos(); v_ult text; v_filas jsonb;
  num text := 'replace(nullif(trim(%s), ''''), '','', ''.'')::numeric';
BEGIN
  SELECT firma INTO v_ult FROM precios.cargas ORDER BY id DESC LIMIT 1;
  IF NOT forzar AND v_ult IS NOT DISTINCT FROM v_firma THEN
    RETURN jsonb_build_object('cambiado', false, 'firma', v_firma);
  END IF;

  CREATE TEMP TABLE _f (a text, b text, c text, d text, e text, f text, g text, h text, i text) ON COMMIT DROP;
  CREATE TEMP TABLE _p (a text, b text, c text, d text) ON COMMIT DROP;
  CREATE TEMP TABLE _c (a text, b text) ON COMMIT DROP;
  CREATE TEMP TABLE _s (a text, b text) ON COMMIT DROP;
  CREATE TEMP TABLE _k (a text, b text, c text, d text, e text, f text, g text) ON COMMIT DROP;
  COPY _f FROM '/datos_jupiter/fact_precios.csv' WITH (FORMAT csv, HEADER true, DELIMITER ';', ENCODING 'UTF8');
  COPY _p FROM '/datos_jupiter/dim_producto.csv' WITH (FORMAT csv, HEADER true, DELIMITER ';', ENCODING 'UTF8');
  COPY _c FROM '/datos_jupiter/dim_categoria_principal.csv' WITH (FORMAT csv, HEADER true, DELIMITER ';', ENCODING 'UTF8');
  COPY _s FROM '/datos_jupiter/dim_supermercado.csv' WITH (FORMAT csv, HEADER true, DELIMITER ';', ENCODING 'UTF8');
  COPY _k FROM '/datos_jupiter/cesta_precios.csv' WITH (FORMAT csv, HEADER true, DELIMITER ';', ENCODING 'UTF8');
  CREATE TEMP TABLE _e (id_compra text, fecha date, id_cliente text, id_producto text) ON COMMIT DROP;
  COPY _e FROM '/datos_jupiter/df_compras_100000.csv' WITH (FORMAT csv, HEADER true, DELIMITER ',', ENCODING 'UTF8');

  TRUNCATE precios.precios, precios.productos, precios.categorias, precios.supermercados, precios.cesta, precios.eatgo_mix, precios.eatgo_info;
  INSERT INTO precios.supermercados SELECT a, b, initcap(b) FROM _s;
  INSERT INTO precios.categorias SELECT a::int, b FROM _c;
  INSERT INTO precios.productos SELECT DISTINCT ON (a) a, b, c, nullif(d, '') FROM _p ORDER BY a;
  INSERT INTO precios.precios
  SELECT a, b, nullif(c, '')::int, to_date(nullif(d, ''), 'DD/MM/YYYY'), e,
         replace(nullif(trim(f), ''), ',', '.')::numeric, replace(nullif(trim(g), ''), ',', '.')::numeric,
         h, upper(trim(i)) = 'SI',
         CASE WHEN replace(nullif(trim(g), ''), ',', '.')::numeric > 0 AND lower(trim(h)) IN ('kg', 'l', 'ud')
              THEN lower(trim(h)) END
  FROM _f;
  INSERT INTO precios.cesta
  SELECT a, b, c, d, replace(nullif(trim(e), ''), ',', '.')::numeric,
         replace(nullif(trim(f), ''), ',', '.')::numeric, replace(nullif(trim(g), ''), ',', '.')::numeric FROM _k;

  -- Eat&Go: cada id_producto es el hash de una clave de producto (M1_ o M3_); se toma su categoría y unidad del dato más reciente.
  CREATE TEMP TABLE _cat ON COMMIT DROP AS
  WITH ids AS (SELECT id_producto, count(*) AS n FROM _e GROUP BY id_producto)
  SELECT DISTINCT ON (i.id_producto) i.id_producto, i.n, f.id_categoria, f.unidad_base
  FROM ids i JOIN precios.precios f ON substr(f.clave, 4) = i.id_producto ORDER BY i.id_producto, f.fecha DESC;
  INSERT INTO precios.eatgo_mix SELECT id_categoria, unidad_base, count(*), sum(n) FROM _cat
  WHERE id_categoria > 0 AND unidad_base IS NOT NULL GROUP BY id_categoria, unidad_base;
  INSERT INTO precios.eatgo_info SELECT count(*), count(DISTINCT id_producto),
    (SELECT count(*) FROM _cat),
    count(DISTINCT id_cliente), min(fecha), max(fecha) FROM _e;

  v_filas := jsonb_build_object(
    'precios', (SELECT count(*) FROM precios.precios), 'productos', (SELECT count(*) FROM precios.productos),
    'categorias', (SELECT count(*) FROM precios.categorias), 'supermercados', (SELECT count(*) FROM precios.supermercados),
    'cesta', (SELECT count(*) FROM precios.cesta), 'compras_eatgo', (SELECT compras FROM precios.eatgo_info));
  INSERT INTO precios.cargas (firma, filas, resumen) VALUES (v_firma, v_filas, precios.resumen());
  RETURN jsonb_build_object('cambiado', true, 'firma', v_firma, 'filas', v_filas);
END $$;

-- Base de comparación: igual que "Productos EDA válidos" (septiembre, comparables, categoría > 0, unidad válida, periodo actual).
CREATE OR REPLACE VIEW precios.v_base_sept AS
SELECT p.*, s.cadena, c.nombre AS categoria
FROM precios.precios p
JOIN precios.productos pr ON pr.clave = p.clave AND pr.periodo = 'actual'
JOIN precios.supermercados s ON s.id = p.id_supermercado
JOIN precios.categorias c ON c.id = p.id_categoria
WHERE p.en_comparacion AND p.scrapeo = 'septiembre' AND p.id_categoria > 0 AND p.unidad_base IS NOT NULL;

-- Mediana por cadena, categoría y unidad, con las reglas de "Mediana precio EDA": >= 30 filas y unidad >= 25 % de la categoría.
CREATE OR REPLACE VIEW precios.v_mediana_unidad AS
WITH cuenta AS (
  SELECT categoria, unidad_base, count(*) AS n_unidad,
         sum(count(*)) OVER (PARTITION BY categoria) AS n_categoria
  FROM precios.v_base_sept GROUP BY categoria, unidad_base
)
SELECT b.cadena, b.categoria, b.unidad_base, count(*) AS filas,
       percentile_cont(0.5) WITHIN GROUP (ORDER BY b.precio_referencia) AS mediana,
       (c.n_unidad::numeric / c.n_categoria) AS peso_unidad
FROM precios.v_base_sept b
JOIN cuenta c USING (categoria, unidad_base)
WHERE b.precio_referencia > 0
GROUP BY b.cadena, b.categoria, b.unidad_base, c.n_unidad, c.n_categoria
HAVING count(*) >= 30 AND c.n_unidad::numeric / c.n_categoria >= 0.25;

-- Índice frente a Mercadona dentro de cada categoría y unidad (comparación homogénea: €/kg con €/kg, etc.).
CREATE OR REPLACE VIEW precios.v_indice_unidad AS
SELECT m.cadena, m.categoria, m.unidad_base, m.filas, m.mediana, me.mediana AS mediana_mercadona,
       m.mediana / me.mediana * 100 AS indice
FROM precios.v_mediana_unidad m
JOIN precios.v_mediana_unidad me ON me.cadena = 'Mercadona' AND me.categoria = m.categoria AND me.unidad_base = m.unidad_base
WHERE m.cadena <> 'Mercadona';

-- KPI por cadena (= "KPI Indice mediano …"): mediana de los índices categoría-unidad.
CREATE OR REPLACE VIEW precios.v_kpi_cadena AS
SELECT cadena, round(percentile_cont(0.5) WITHIN GROUP (ORDER BY indice)::numeric) AS indice,
       count(*) AS pares_categoria_unidad
FROM precios.v_indice_unidad GROUP BY cadena;

-- Índice por categoría CORREGIDO: mediana de sus índices por unidad (nunca mezcla €/kg con €/ud).
CREATE OR REPLACE VIEW precios.v_indice_categoria AS
SELECT cadena, categoria, round(percentile_cont(0.5) WITHIN GROUP (ORDER BY indice)::numeric) AS indice,
       string_agg(unidad_base || '=' || round(indice), ', ' ORDER BY unidad_base) AS detalle_unidades,
       sum(filas) AS filas
FROM precios.v_indice_unidad GROUP BY cadena, categoria;

-- Dinámica de precios (= medidas de Marcos): scrapeo anterior (julio/agosto) frente a septiembre, por producto.
CREATE OR REPLACE VIEW precios.v_dinamica AS
WITH por_producto AS (
  SELECT s.cadena, p.clave,
         max(p.precio) FILTER (WHERE p.scrapeo IN ('julio', 'agosto')) AS antes,
         max(p.precio) FILTER (WHERE p.scrapeo = 'septiembre') AS despues
  FROM precios.precios p JOIN precios.supermercados s ON s.id = p.id_supermercado
  GROUP BY s.cadena, p.clave
), ambos AS (SELECT * FROM por_producto WHERE antes IS NOT NULL AND despues IS NOT NULL)
SELECT cadena, count(*) AS productos_en_ambos,
       count(*) FILTER (WHERE despues > antes) AS suben,
       count(*) FILTER (WHERE despues < antes) AS bajan,
       round(count(*) FILTER (WHERE despues <> antes)::numeric / count(*), 4) AS pct_cambian,
       round(count(*) FILTER (WHERE despues > antes)::numeric / count(*), 4) AS pct_suben,
       round(count(*) FILTER (WHERE despues < antes)::numeric / count(*), 4) AS pct_bajan,
       round((percentile_cont(0.5) WITHIN GROUP (ORDER BY despues / antes - 1) FILTER (WHERE despues > antes))::numeric, 4) AS subida_tipica,
       round((percentile_cont(0.5) WITHIN GROUP (ORDER BY 1 - despues / antes) FILTER (WHERE despues < antes))::numeric, 4) AS bajada_tipica
FROM ambos GROUP BY cadena HAVING count(*) > 0;

-- Productos nuevos y retirados de Mercadona (julio frente a septiembre).
CREATE OR REPLACE VIEW precios.v_altas_bajas_mercadona AS
WITH j AS (SELECT DISTINCT clave FROM precios.precios WHERE id_supermercado = 'M1' AND scrapeo = 'julio'),
     s AS (SELECT DISTINCT clave FROM precios.precios WHERE id_supermercado = 'M1' AND scrapeo = 'septiembre')
SELECT (SELECT count(*) FROM s WHERE clave NOT IN (SELECT clave FROM j)) AS nuevos,
       (SELECT count(*) FROM j WHERE clave NOT IN (SELECT clave FROM s)) AS retirados;

-- Todo lo que necesita el informe, en un único JSON (solo agregados).
CREATE OR REPLACE FUNCTION precios.resumen() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = precios, pg_catalog AS $$
SELECT jsonb_build_object(
  'ultima_carga', (SELECT jsonb_build_object('fecha', cargado, 'filas', filas) FROM precios.cargas ORDER BY id DESC LIMIT 1),
  'kpi_cadena', (SELECT jsonb_agg(to_jsonb(k) ORDER BY indice) FROM precios.v_kpi_cadena k),
  'indice_categoria', (SELECT jsonb_agg(jsonb_build_object('cadena', cadena, 'categoria', categoria, 'indice', indice, 'unidades', detalle_unidades, 'filas', filas) ORDER BY cadena, indice DESC) FROM precios.v_indice_categoria),
  'dinamica', (SELECT jsonb_agg(to_jsonb(d) ORDER BY cadena) FROM precios.v_dinamica d),
  'mercadona_altas_bajas', (SELECT to_jsonb(a) FROM precios.v_altas_bajas_mercadona a)
);
$$;

-- ===== Cesta Eat&Go (solo agregados) =====
-- Mediana de septiembre por cadena, categoría y unidad, exigiendo al menos 10 productos en esa cadena.
CREATE OR REPLACE VIEW precios.v_mediana_cesta AS
SELECT cadena, id_categoria, categoria, unidad_base, count(*) AS productos,
       percentile_cont(0.5) WITHIN GROUP (ORDER BY precio_referencia) AS mediana
FROM precios.v_base_sept WHERE precio_referencia > 0
GROUP BY cadena, id_categoria, categoria, unidad_base HAVING count(*) >= 10;

-- Cada línea de la cesta: una categoría-unidad con su peso en las compras de Eat&Go y el precio mediano en cada cadena.
CREATE OR REPLACE VIEW precios.v_cesta_eatgo_lineas AS
SELECT c.nombre AS categoria, x.unidad_base, x.compras,
       round(x.compras::numeric / sum(x.compras) OVER () , 4) AS peso,
       m.cadena, round(m.mediana::numeric, 3) AS precio_unidad,
       count(m.cadena) OVER (PARTITION BY x.id_categoria, x.unidad_base) AS cadenas_con_precio
FROM precios.eatgo_mix x
JOIN precios.categorias c ON c.id = x.id_categoria
LEFT JOIN precios.v_mediana_cesta m ON m.id_categoria = x.id_categoria AND m.unidad_base = x.unidad_base;

-- Por cadena: % de la cesta con precio comparable y coste de la cesta COMÚN (líneas con precio en las 4 cadenas),
-- comprando una unidad de referencia (1 kg, 1 l o 1 ud) por cada 100 compras de Eat&Go.
CREATE OR REPLACE VIEW precios.v_cesta_eatgo AS
WITH tot AS (SELECT sum(compras) AS t FROM precios.eatgo_mix),
comun AS (SELECT * FROM precios.v_cesta_eatgo_lineas WHERE cadenas_con_precio = 4)
SELECT s.cadena,
       round((SELECT coalesce(sum(compras), 0) FROM precios.v_cesta_eatgo_lineas l WHERE l.cadena = s.cadena)::numeric / (SELECT t FROM tot), 4) AS cobertura,
       round((SELECT sum(peso * 100 * precio_unidad) FROM comun c WHERE c.cadena = s.cadena), 2) AS coste_cesta_comun,
       round(100 * (SELECT sum(peso * precio_unidad) FROM comun c WHERE c.cadena = s.cadena)
                 / (SELECT sum(peso * precio_unidad) FROM comun c WHERE c.cadena = 'Mercadona')) AS indice
FROM precios.supermercados s;

-- Cesta típica del equipo (cesta_precios.csv): 29 productos, 1 unidad de cada, en cada cadena.
CREATE OR REPLACE VIEW precios.v_cesta_tipica AS
WITH b AS (SELECT k.*, s.cadena, min(precio_tipica) OVER (PARTITION BY tipo) AS min_tipo FROM precios.cesta k JOIN precios.supermercados s ON s.id = k.id_supermercado)
SELECT cadena, count(*) AS productos, round(sum(precio_tipica), 2) AS coste_tipica,
       round(sum(precio_marca_blanca), 2) AS coste_marca_blanca, round(sum(precio_minimo), 2) AS coste_minimo,
       count(*) FILTER (WHERE precio_tipica = min_tipo) AS productos_mas_barata,
       round(100 * sum(precio_tipica) / (SELECT sum(precio_tipica) FROM b WHERE cadena = 'Mercadona')) AS indice
FROM b GROUP BY cadena;

CREATE OR REPLACE FUNCTION precios.cesta() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = precios, pg_catalog AS $$
SELECT jsonb_build_object(
  'muestra', (SELECT to_jsonb(i) FROM precios.eatgo_info i),
  'eatgo_por_cadena', (SELECT jsonb_agg(to_jsonb(c) ORDER BY indice NULLS LAST) FROM precios.v_cesta_eatgo c),
  'eatgo_lineas', (SELECT jsonb_agg(jsonb_build_object('categoria', categoria, 'unidad', unidad_base, 'peso', peso, 'precios', precios, 'cadenas_con_precio', cadenas_con_precio) ORDER BY peso DESC)
                   FROM (SELECT categoria, unidad_base, peso, cadenas_con_precio, jsonb_object_agg(coalesce(cadena, '-'), precio_unidad) AS precios
                         FROM precios.v_cesta_eatgo_lineas GROUP BY categoria, unidad_base, peso, cadenas_con_precio) z),
  'cesta_tipica', (SELECT jsonb_agg(to_jsonb(t) ORDER BY coste_tipica) FROM precios.v_cesta_tipica t)
);
$$;

-- ===== Alertas: comparan la foto de medidas de la última carga con la anterior =====
CREATE OR REPLACE FUNCTION precios.alertas() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = precios, pg_catalog AS $$
WITH u AS (SELECT resumen, row_number() OVER (ORDER BY id DESC) AS rn FROM precios.cargas WHERE resumen IS NOT NULL),
act AS (SELECT resumen r FROM u WHERE rn = 1), ant AS (SELECT resumen r FROM u WHERE rn = 2),
kpi AS (
  SELECT 'Índice de ' || (a.e->>'cadena') || ': ' || (b.e->>'indice') || ' → ' || (a.e->>'indice') AS texto,
         abs((a.e->>'indice')::numeric / (b.e->>'indice')::numeric - 1) AS cambio
  FROM jsonb_array_elements((SELECT r FROM act)->'kpi_cadena') a(e)
  JOIN jsonb_array_elements((SELECT r FROM ant)->'kpi_cadena') b(e) ON a.e->>'cadena' = b.e->>'cadena'),
cat AS (
  SELECT (a.e->>'cadena') || ' · ' || upper(left(a.e->>'categoria', 1)) || lower(substr(a.e->>'categoria', 2)) || ': ' || (b.e->>'indice') || ' → ' || (a.e->>'indice') AS texto,
         abs((a.e->>'indice')::numeric / (b.e->>'indice')::numeric - 1) AS cambio
  FROM jsonb_array_elements((SELECT r FROM act)->'indice_categoria') a(e)
  JOIN jsonb_array_elements((SELECT r FROM ant)->'indice_categoria') b(e) ON a.e->>'cadena' = b.e->>'cadena' AND a.e->>'categoria' = b.e->>'categoria'),
din AS (
  SELECT (a.e->>'cadena') || ': productos que suben ' || (b.e->>'suben') || ' → ' || (a.e->>'suben') AS texto,
         abs((a.e->>'suben')::int - (b.e->>'suben')::int) AS dif
  FROM jsonb_array_elements((SELECT r FROM act)->'dinamica') a(e)
  JOIN jsonb_array_elements((SELECT r FROM ant)->'dinamica') b(e) ON a.e->>'cadena' = b.e->>'cadena'),
todas AS (
  SELECT 1 AS o, texto || ' (' || round(cambio * 100) || ' %)' AS texto FROM kpi WHERE cambio >= 0.10
  UNION ALL SELECT 2, texto || ' (' || round(cambio * 100) || ' %)' FROM cat WHERE cambio >= 0.10
  UNION ALL SELECT 3, texto FROM din WHERE dif > 100)
SELECT jsonb_build_object('hay_anterior', EXISTS (SELECT 1 FROM ant),
  'umbrales', 'índice por cadena o por categoría que se mueve un 10 % o más; más de 100 productos de diferencia en los que suben',
  'alertas', coalesce((SELECT jsonb_agg(texto ORDER BY o, texto) FROM todas), '[]'::jsonb));
$$;

-- Permisos: n8n solo lee resultados (lector) y lanza la recarga (agente); nadie más escribe.
REVOKE ALL ON FUNCTION precios.recargar(boolean), precios.firma_archivos(), precios.resumen(), precios.cesta(), precios.alertas() FROM PUBLIC;
GRANT USAGE ON SCHEMA precios TO lector, agente;
GRANT SELECT ON ALL TABLES IN SCHEMA precios TO lector;
GRANT EXECUTE ON FUNCTION precios.resumen(), precios.cesta(), precios.alertas() TO lector, agente;
GRANT EXECUTE ON FUNCTION precios.recargar(boolean), precios.firma_archivos() TO agente;
