# La Pulpe: de video crudo a reel listo, sin editar

**Caso de DCC Consultoría IT** · Automatización de contenido · nov 2026 · Estado: piloto

## El problema
Una pulpería de comida tradicional argentina quería publicar reels seguido, pero editar cada video (formato vertical, subtítulos, caption, hashtags) le llevaba horas que no tenía.

## La solución
El dueño filma con el celular y sube el video a una carpeta de Google Drive. Un flujo de n8n hace el resto:
1. Lo pasa a vertical 9:16, lo recorta a 90 s y empareja el volumen (FFmpeg).
2. Lo transcribe (Whisper en Groq) y le **quema subtítulos** grandes de 4 palabras.
3. Claude escribe título, portada, caption y hashtags con la voz del local, sin inventar precios ni fechas.
4. Deja el `.mp4` y el caption en la carpeta **Listos** y avisa por mail.

Costo de API: unos centavos de dólar por reel.

![Ejemplo de subtítulos](docs/ejemplo-subtitulos.png)

## Stack
n8n (Hostinger VPS) · FFmpeg · Groq Whisper · Claude (Anthropic) · Google Drive · Gmail · Supabase (v2)

## Qué hay en este repo
| Archivo | Contenido |
|---|---|
| [`docs/LEEME-crudo-a-listos.md`](docs/LEEME-crudo-a-listos.md) | Guía de instalación paso a paso, costos y próximos pasos |
| [`docs/voz-y-menu.md`](docs/voz-y-menu.md) | Voz de marca para los textos |
| [`n8n/workflow-crudo-a-listos.json`](n8n/workflow-crudo-a-listos.json) | Flujo de n8n para importar (20 nodos), sin credenciales ni IDs |
| [`n8n/Dockerfile`](n8n/Dockerfile) | Imagen de n8n con FFmpeg |

> No hay credenciales en este repo: las credenciales se cargan en n8n y los IDs de carpetas quedan como `COMPLETAR`.

## Versión multi-cliente (Multiredes)
El mismo proceso, ahora como servicio para varios clientes, con planes, cobro por Mercado Pago y alta y baja automáticas.

| Archivo | Contenido |
|---|---|
| `n8n/videos-todos-los-clientes.json` | Flujo único que procesa los videos de todos los clientes |
| `n8n/fotos-todos-los-clientes.json` | Flujo de fotos y carruseles |
| `n8n/pagina-subida-api.json` | API de la página donde cada cliente sube su material |
| `n8n/alta-cobro-baja.json` | Alta, cobro con Mercado Pago y baja ([explicación](docs/etapa-3-alta-cobro-baja.md)) |
| `supabase/migrations/` | Tablas y funciones de la base de clientes (planes, videos, cobros) |
| `docs/subir/` | Páginas para el cliente: alta, subida y gracias |
| `scripts/` | Generadores de los flujos de n8n |

---
DCC Consultoría IT · Soluciones para profesionales que quieren ordenarse y escalar.
