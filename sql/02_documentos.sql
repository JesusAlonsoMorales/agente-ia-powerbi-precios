-- Demo 3: presupuestos y facturas (DATOS FICTICIOS).
-- Esquema "docs" separado de "demo": regenerar las ventas (01) no borra los documentos.
-- El agente NO escribe en tablas: solo llama a funciones que validan, numeran y calculan totales.
-- Nota: son documentos de demostración. Un software que emita facturas reales en España
-- puede estar sujeto a VERI*FACTU aunque luego se pasen a la gestoría.

DROP SCHEMA IF EXISTS docs CASCADE;
CREATE SCHEMA docs;
SET search_path = docs;

CREATE TABLE empresa (
  id int PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  nombre text NOT NULL, nif text NOT NULL, direccion text NOT NULL, email text NOT NULL, iban text
);
INSERT INTO empresa VALUES (1, 'Café & Co Distribución S.L. (ficticia)', 'B00000000',
  'Calle Ejemplo 1, 28001 Madrid', 'facturacion@cafeyco.example', 'ES00 0000 0000 0000 0000 0000');

CREATE TABLE clientes (
  cliente_id serial PRIMARY KEY,
  nombre text NOT NULL UNIQUE, nif text NOT NULL, email text NOT NULL,
  direccion text NOT NULL, ciudad text NOT NULL
);
INSERT INTO clientes (nombre, nif, email, direccion, ciudad) VALUES
 ('Cafetería La Plaza S.L.',        'B11111111', 'compras@laplaza.example',      'Plaza Mayor 3',        'Madrid'),
 ('Hotel Mirador del Puerto S.A.',  'A22222222', 'administracion@mirador.example','Av. del Puerto 45',   'Valencia'),
 ('Restaurante El Olivo',           'B33333333', 'pedidos@elolivo.example',      'C/ Feria 12',          'Sevilla'),
 ('Oficinas Norte Coworking S.L.',  'B44444444', 'office@nortecw.example',       'Gran Vía 20',          'Bilbao'),
 ('Panadería Hermanos Ruiz',        'B55555555', 'info@hruiz.example',           'C/ Mayor 7',           'Zaragoza'),
 ('Librería Café Página 9',         'B66666666', 'hola@pagina9.example',         'C/ Libreros 9',        'Barcelona');

CREATE TABLE contadores (serie text PRIMARY KEY, anio int NOT NULL, ultimo int NOT NULL DEFAULT 0);

CREATE TABLE documentos (
  doc_id        serial PRIMARY KEY,
  tipo          text NOT NULL CHECK (tipo IN ('presupuesto','factura')),
  codigo        text NOT NULL UNIQUE,                -- P-2026-0001 / F-2026-0001
  cliente_id    int  NOT NULL REFERENCES clientes,
  fecha         date NOT NULL DEFAULT current_date,
  fecha_limite  date NOT NULL,                       -- validez (presupuesto) o vencimiento (factura)
  estado        text NOT NULL DEFAULT 'emitido' CHECK (estado IN ('emitido','facturado','anulado')),
  presupuesto_origen int REFERENCES documentos(doc_id),
  base          numeric(12,2) NOT NULL,
  cuota_iva     numeric(12,2) NOT NULL,
  total         numeric(12,2) NOT NULL,
  notas         text,
  creado_en     timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE documento_lineas (
  doc_id          int NOT NULL REFERENCES documentos ON DELETE CASCADE,
  n               int NOT NULL,
  descripcion     text NOT NULL,
  cantidad        numeric(10,2) NOT NULL CHECK (cantidad > 0),
  precio_unitario numeric(10,2) NOT NULL CHECK (precio_unitario >= 0),
  descuento_pct   numeric(5,2)  NOT NULL DEFAULT 0 CHECK (descuento_pct BETWEEN 0 AND 100),
  iva_pct         numeric(4,2)  NOT NULL CHECK (iva_pct IN (0,4,10,21)),
  base_linea      numeric(12,2) NOT NULL,
  PRIMARY KEY (doc_id, n)
);

-- Siguiente número de una serie, sin huecos ni duplicados (bloquea la fila del contador).
CREATE FUNCTION siguiente_codigo(p_serie text) RETURNS text LANGUAGE plpgsql AS $$
DECLARE v_anio int := extract(year FROM current_date); v_n int;
BEGIN
  INSERT INTO contadores (serie, anio, ultimo) VALUES (p_serie, v_anio, 0) ON CONFLICT (serie) DO NOTHING;
  UPDATE contadores
     SET ultimo = CASE WHEN anio = v_anio THEN ultimo + 1 ELSE 1 END, anio = v_anio
   WHERE serie = p_serie
  RETURNING ultimo INTO v_n;
  RETURN format('%s-%s-%s', p_serie, v_anio, lpad(v_n::text, 4, '0'));
END $$;

-- Inserta un documento a partir de líneas JSON y devuelve su resumen.
-- p_lineas: [{"producto_id":3,"cantidad":10}, {"descripcion":"Portes","cantidad":1,"precio_unitario":15,"iva_pct":21}]
-- Si viene producto_id, nombre y precio salen del catálogo (demo.productos) y el IVA por defecto es 10 %.
CREATE FUNCTION _crear_documento(p_tipo text, p_cliente text, p_lineas jsonb, p_notas text, p_origen int)
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  v_cliente clientes%ROWTYPE; v_doc int; v_codigo text; l jsonb; v_n int := 0;
  v_desc text; v_precio numeric; v_iva numeric; v_cant numeric; v_dto numeric; v_base numeric;
BEGIN
  SELECT * INTO v_cliente FROM clientes
   WHERE nombre ILIKE p_cliente OR nif = upper(p_cliente) OR cliente_id::text = p_cliente;
  IF NOT FOUND THEN
    SELECT * INTO v_cliente FROM clientes WHERE nombre ILIKE '%' || p_cliente || '%';
    IF NOT FOUND THEN RAISE EXCEPTION 'Cliente "%" no encontrado', p_cliente; END IF;
    IF (SELECT count(*) FROM clientes WHERE nombre ILIKE '%' || p_cliente || '%') > 1 THEN
      RAISE EXCEPTION 'Cliente "%" ambiguo: indica el nombre completo o el NIF', p_cliente;
    END IF;
  END IF;
  IF p_lineas IS NULL OR jsonb_typeof(p_lineas) <> 'array' OR jsonb_array_length(p_lineas) = 0 THEN
    RAISE EXCEPTION 'El documento necesita al menos una línea';
  END IF;

  v_codigo := siguiente_codigo(CASE p_tipo WHEN 'presupuesto' THEN 'P' ELSE 'F' END);
  INSERT INTO documentos (tipo, codigo, cliente_id, fecha_limite, presupuesto_origen, base, cuota_iva, total, notas)
  VALUES (p_tipo, v_codigo, v_cliente.cliente_id,
          current_date + CASE p_tipo WHEN 'presupuesto' THEN 30 ELSE 30 END,
          p_origen, 0, 0, 0, p_notas)
  RETURNING doc_id INTO v_doc;

  FOR l IN SELECT * FROM jsonb_array_elements(p_lineas) LOOP
    v_n := v_n + 1;
    v_cant := (l->>'cantidad')::numeric;
    v_dto  := coalesce((l->>'descuento_pct')::numeric, 0);
    IF l ? 'producto_id' THEN
      SELECT nombre, precio INTO v_desc, v_precio FROM demo.productos WHERE producto_id = (l->>'producto_id')::int;
      IF NOT FOUND THEN RAISE EXCEPTION 'Producto % no existe en el catálogo', l->>'producto_id'; END IF;
      v_precio := coalesce((l->>'precio_unitario')::numeric, v_precio);
      v_iva := coalesce((l->>'iva_pct')::numeric, 10);
    ELSE
      v_desc := l->>'descripcion'; v_precio := (l->>'precio_unitario')::numeric; v_iva := coalesce((l->>'iva_pct')::numeric, 21);
      IF v_desc IS NULL OR v_precio IS NULL THEN
        RAISE EXCEPTION 'Línea %: sin producto_id hace falta descripcion y precio_unitario', v_n;
      END IF;
    END IF;
    v_base := round(v_cant * v_precio * (1 - v_dto / 100), 2);
    INSERT INTO documento_lineas VALUES (v_doc, v_n, v_desc, v_cant, v_precio, v_dto, v_iva, v_base);
  END LOOP;

  UPDATE documentos d SET
    base = s.base, cuota_iva = s.iva, total = s.base + s.iva
  FROM (SELECT sum(base_linea) AS base, sum(round(base_linea * iva_pct / 100, 2)) AS iva
          FROM documento_lineas WHERE doc_id = v_doc) s
  WHERE d.doc_id = v_doc;

  RETURN documento_json(v_codigo);
END $$;

-- Documento completo (cabecera, cliente, emisor y líneas) en JSON, para el agente y para el PDF.
CREATE FUNCTION documento_json(p_codigo text) RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT jsonb_build_object(
    'codigo', d.codigo, 'tipo', d.tipo, 'fecha', d.fecha, 'fecha_limite', d.fecha_limite, 'estado', d.estado,
    'base', d.base, 'cuota_iva', d.cuota_iva, 'total', d.total, 'notas', d.notas,
    'presupuesto_origen', (SELECT codigo FROM documentos o WHERE o.doc_id = d.presupuesto_origen),
    'emisor', (SELECT to_jsonb(e) - 'id' FROM empresa e),
    'cliente', to_jsonb(c),
    'lineas', (SELECT jsonb_agg(to_jsonb(l) - 'doc_id' ORDER BY l.n) FROM documento_lineas l WHERE l.doc_id = d.doc_id))
  FROM documentos d JOIN clientes c USING (cliente_id)
  WHERE d.codigo = upper(p_codigo)
$$;

-- API pública para el agente (SECURITY DEFINER: el rol del agente no puede tocar tablas).
CREATE FUNCTION crear_presupuesto(p_cliente text, p_lineas jsonb, p_notas text DEFAULT NULL)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path = docs, pg_temp AS
$$ SELECT _crear_documento('presupuesto', p_cliente, p_lineas, p_notas, NULL) $$;

CREATE FUNCTION crear_factura(p_cliente text, p_lineas jsonb, p_notas text DEFAULT NULL)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path = docs, pg_temp AS
$$ SELECT _crear_documento('factura', p_cliente, p_lineas, p_notas, NULL) $$;

-- Convierte un presupuesto emitido en factura (copia líneas) y lo marca como facturado.
CREATE FUNCTION facturar_presupuesto(p_codigo text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = docs, pg_temp AS $$
DECLARE p documentos%ROWTYPE; v_lineas jsonb; v_res jsonb;
BEGIN
  SELECT * INTO p FROM documentos WHERE codigo = upper(p_codigo) AND tipo = 'presupuesto' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Presupuesto % no encontrado', p_codigo; END IF;
  IF p.estado <> 'emitido' THEN RAISE EXCEPTION 'El presupuesto % está %', p.codigo, p.estado; END IF;
  SELECT jsonb_agg(jsonb_build_object('descripcion', descripcion, 'cantidad', cantidad,
           'precio_unitario', precio_unitario, 'descuento_pct', descuento_pct, 'iva_pct', iva_pct) ORDER BY n)
    INTO v_lineas FROM documento_lineas WHERE doc_id = p.doc_id;
  v_res := _crear_documento('factura', p.cliente_id::text, v_lineas, 'Según presupuesto ' || p.codigo, p.doc_id);
  UPDATE documentos SET estado = 'facturado' WHERE doc_id = p.doc_id;
  RETURN v_res;
END $$;

CREATE FUNCTION ver_documento(p_codigo text) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = docs, pg_temp AS $$ SELECT documento_json(p_codigo) $$;

-- Vista de consulta para el agente.
CREATE VIEW v_documentos AS
SELECT d.codigo, d.tipo, d.fecha, d.fecha_limite, d.estado, c.nombre AS cliente, d.base, d.cuota_iva, d.total
FROM documentos d JOIN clientes c USING (cliente_id);

-- Rol del agente: lee ventas y documentos; solo escribe a través de las funciones.
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'agente') THEN
    CREATE ROLE agente LOGIN PASSWORD 'CAMBIAR_agente';
  END IF;
END $$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA docs FROM PUBLIC;
GRANT USAGE ON SCHEMA docs, demo TO agente;
GRANT SELECT ON ALL TABLES IN SCHEMA demo TO agente;
GRANT SELECT ON clientes, v_documentos, empresa TO agente;
GRANT EXECUTE ON FUNCTION crear_presupuesto(text, jsonb, text), crear_factura(text, jsonb, text),
                          facturar_presupuesto(text), ver_documento(text) TO agente;

-- Usuario de solo lectura (lector): la herramienta de consultas del agente usa este usuario,
-- así ninguna consulta escrita por la IA puede crear ni modificar nada.
GRANT USAGE ON SCHEMA docs TO lector;
GRANT SELECT ON docs.clientes, docs.v_documentos, docs.empresa TO lector;
ALTER ROLE lector SET default_transaction_read_only = on;
ALTER ROLE lector SET statement_timeout = '15s';