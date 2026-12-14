CREATE TABLE IF NOT EXISTS docs.chat_historial (
  id bigserial PRIMARY KEY,
  chat_id text NOT NULL,
  rol text NOT NULL CHECK (rol IN ('usuario','asistente')),
  texto text NOT NULL,
  creado timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS chat_historial_chat_idx ON docs.chat_historial (chat_id, id);
GRANT SELECT, INSERT ON docs.chat_historial TO agente;
GRANT USAGE ON SEQUENCE docs.chat_historial_id_seq TO agente;
