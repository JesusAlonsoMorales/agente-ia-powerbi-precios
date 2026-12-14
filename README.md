# Agente de IA sobre un modelo de Power BI · Proyecto Júpiter

**Caso de estudio:** automatización con n8n, PostgreSQL y Claude que convierte un modelo de Power BI de precios de supermercados en informes automáticos, alertas y un asistente al que se le pregunta por Telegram. Todo funciona en **solo lectura** sobre los datos originales.

> Proyecto de análisis de precios: Mercadona frente a Carrefour, Dia y Consum.
> Unos 38.500 productos comparados, 26 categorías y varios scrapeos entre julio y septiembre.

---

## El problema

El equipo tenía un buen modelo en Power BI, con 12 tablas y 84 medidas DAX, pero:

- Para ver las cifras había que abrir el `.pbix` y saber dónde mirar.
- Nadie se enteraba cuando llegaban datos nuevos.
- Una medida daba **valores imposibles** sin que nadie lo notara: un índice de precio de **13.370** (+13.270 %) en Fitoterapia y de **4** (−96 %) en Cacao.

## La solución

```mermaid
flowchart LR
    D[(Google Drive<br/>CSV del proyecto)] -- copia diaria<br/>solo lectura --> L[Carpeta local]
    L -- montada :ro --> P[(PostgreSQL<br/>esquema precios)]
    PBI[Power BI Desktop<br/>modelo DAX] -. cuadre de cifras .-> P
    P --> N{{n8n}}
    N -- solo agregados --> C[Claude Haiku<br/>redacta hallazgos]
    C --> N
    N --> G[Gotenberg<br/>HTML → PDF]
    N --> E[Email: informe + PDF<br/>cesta + alertas]
    T[Telegram] <--> A[Agente n8n<br/>Claude Sonnet]
    A -- SELECT con rol lector --> P
```

| Pieza | Qué hace |
|---|---|
| **Copia de solo lectura** | Una tarea de Windows copia cada día los CSV de la carpeta compartida a una carpeta local. Nunca escribe en Drive ni toca el `.pbix`. |
| **PostgreSQL (`precios`)** | Carga los CSV y replica en SQL las medidas clave del modelo DAX. Detecta los cambios por la huella de los archivos (tamaño y fecha). |
| **n8n · informe automático** | Cada mañana, si los datos han cambiado, recalcula las medidas, **valida que no haya cifras imposibles** y envía el informe. Si encuentra alguna, no envía el informe y avisa. |
| **Claude Haiku** | Redacta 3-5 hallazgos solo con cifras agregadas que ya están en las tablas. Nunca recibe filas individuales. |
| **Gotenberg** | Convierte el informe en un **PDF ejecutivo** de 2 páginas con gráficos, que va adjunto al email. |
| **Alertas** | Envían un email corto solo si una cadena o una categoría se mueve un 10 % o más, o si cambian en más de 100 los productos que suben. |
| **Agente de Telegram** | Responde preguntas en lenguaje natural ("¿cuánto más cara es Carrefour en leche?") con consultas SQL de solo lectura sobre las vistas corregidas. |

## El hallazgo: un error de unidades en la medida DAX

El índice por categoría del modelo comparaba **medianas de unidades distintas**. En Fitoterapia, por ejemplo, enfrentaba la mediana de Carrefour en €/kg (129,5) con la de Mercadona en €/ud (0,15). El resultado era un índice de 13.370 que no tiene sentido.

**Corrección:** en SQL, el índice se calcula **dentro de cada unidad** (€/kg con €/kg, €/l con €/l y €/ud con €/ud) y luego se agrega por categoría. Con eso:

- Las cifras globales del modelo **cuadran exactamente**:

  | Cadena | Índice (Mercadona = 100) | Cambian | Suben | Bajan |
  |---|---|---|---|---|
  | Carrefour | 169 | 23,8 % | 10,7 % | 13,2 % |
  | Consum | 145 | – | – | – |
  | Dia | 124 | 21,2 % | 8,8 % | 12,4 % |
  | Mercadona | 100 | 12,6 % | 7,0 % | 5,6 % |

  Mercadona: 209 productos nuevos y 240 retirados. Consum no tiene scrapeo anterior.
- Desaparecen los valores absurdos.
- Cambia una conclusión de negocio: **"Bebé" parecía un punto débil de Mercadona y no lo es**. El índice de Consum pasa de 72 a 133. Los puntos débiles reales son el café (Consum 83, Dia 96) y el aceite, especias y salsas en Carrefour (99).

## Resultados

- **Informe diario por email**, solo cuando hay datos nuevos, con colores desde el punto de vista de Mercadona (verde favorable, rojo desfavorable, con ▲▼ para no depender solo del color).
- **PDF ejecutivo** con tarjetas KPI, mapa de calor de 26 categorías × 3 cadenas y coste de la cesta típica.
  - Cesta de 29 productos: Mercadona 141,08 €, Dia 183,40 €, Consum 201,46 € y Carrefour 222,76 €.
- **Asistente en Telegram**: respuestas en segundos sin abrir Power BI. Lo comprobé con 6 preguntas y las cifras coincidieron con el modelo en todas.
- **Coste de IA:** céntimos por informe (Claude Haiku para redactar y Claude Sonnet para el chat).

## Capturas

**Workflow de n8n del informe automático:** carga, medidas, validación, Claude, PDF, cesta y alertas.
![Workflow del informe](img/n8n_informe_precios.jpg)

**Agente de Telegram en n8n:** Claude Sonnet con herramientas de consulta de solo lectura.
![Agente de Telegram](img/n8n_agente_telegram.jpg)

**Conversación con el agente.** Las respuestas salen de las vistas SQL corregidas por unidad.
![Chat de Telegram](img/telegram_chat_precios.jpg)

**PDF ejecutivo**, página 1 de 2.
![PDF página 1](img/pdf_pagina1.png)

Vídeo de la demo (33 s, tres preguntas al bot): [`video/demo_bot_precios_v2.mp4`](video/demo_bot_precios_v2.mp4).

## Buenas prácticas aplicadas

- **Solo lectura de extremo a extremo:**
  - La copia solo lee de Drive.
  - La base de datos monta la carpeta en modo `:ro`.
  - El agente usa un rol PostgreSQL que solo puede hacer `SELECT`.
  - Las consultas van siempre parametrizadas, con una sola sentencia y un máximo de 200 filas.
- **La IA no inventa cifras:**
  - Las tablas del informe salen directamente de SQL.
  - Claude solo redacta a partir de ellas.
  - Antes de enviar se validan los rangos posibles.
- **Privacidad:** la muestra de compras (tickets) se guarda y se usa **solo agregada por categoría**. Ni Claude ni el email reciben compras o clientes individuales.
- **Sin secretos en los flujos:** las credenciales están en n8n y en `.env` (fuera de control de versiones). Los JSON exportados no contienen claves.
- **Cuadre con la fuente:** cada medida replicada en SQL se comprobó contra el valor DAX del modelo abierto, consultado en solo lectura.

## Stack

n8n · PostgreSQL 16 · Docker · Claude (Haiku y Sonnet) · Gotenberg · Telegram Bot API · Power BI Desktop (consulta DAX de solo lectura) · PowerShell

## Archivos del proyecto

| Archivo | Contenido |
|---|---|
| `sql/05_precios.sql` | Esquema `precios`: carga, medidas, cesta y alertas |
| `sql/01`–`04` | Datos sintéticos de la tienda de demostración, documentos (presupuestos y facturas) e historial del chat |
| `workflows/precios_jupiter_informe.json` | Workflow de n8n del informe automático |
| `workflows/demo3_*.json` | Workflows del asistente de Telegram (recepción, agente y herramientas) |
| `workflows/demo1_informe_semanal.json` | Informe semanal de ventas de la tienda de demostración |
| `scripts/copiar_datos.ps1` | Copia diaria de solo lectura de los CSV |
| `docker-compose.yml` · `.env.example` | n8n, PostgreSQL y Gotenberg en local |
| `video/` | Demo en vídeo del bot |

Los datos del Proyecto Júpiter **no están en el repositorio**: son del equipo del proyecto. Las cifras de este README son agregados ya publicados en el análisis.

## Cómo montarlo

1. Copia `.env.example` como `.env` y pon tus contraseñas y el token de tu bot de Telegram.
2. `docker compose up -d` levanta n8n (127.0.0.1:5678), PostgreSQL y Gotenberg.
3. Ejecuta los scripts de `sql/` en orden y cambia las contraseñas de los roles `lector` y `agente`.
4. Importa los workflows de `workflows/` en n8n y crea las credenciales (PostgreSQL lector y agente, Anthropic y SMTP). Los JSON solo traen el nombre de cada credencial, no su contenido.
5. Cambia `tu_email@ejemplo.com` por tu dirección y la ruta de `scripts/copiar_datos.ps1` por la de tus CSV.
