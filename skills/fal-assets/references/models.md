# Paramètres des modèles retenus (OpenAPI fal, 2026-09-22)

`fal_gen.py schema <endpoint>` donne la version à jour. Champs communs : `prompt`, `num_images` (1), `seed`, `output_format` (png/jpeg/webp), `sync_mode` (false, laisser). Réponse : `images[]{url,width,height,content_type}` (ou `image{}` pour les outils), parfois `seed`, `description`, `has_nsfw_concepts`.

## Famille `image_size`
Preset `square_hd` (1024²), `square` (512²), `portrait_4_3`, `portrait_16_9`, `landscape_4_3`, `landscape_16_9`, ou `{"width":W,"height":H}`.

- **fal-ai/flux/schnell** (`draft`, 0,003 $/MP) — `num_inference_steps` 4, `guidance_scale` 3.5, `acceleration` none|regular|high, `enable_safety_checker` true.
- **fal-ai/recraft/v3/text-to-image** (`vector` / `illus`, 0,04 $ raster · 0,08 $ vecteur) — `style` : `realistic_image`, `digital_illustration`, `vector_illustration` et sous-styles `vector_illustration/{line_art,linocut,engraving,thin,bold_stroke,roundish_flat,flat… }`, `digital_illustration/{pixel_art,hand_drawn,2d_art_poster,pop_art,noir,…}`, `realistic_image/{studio_portrait,natural_light,hdr,b_and_w,…}` ; `colors` `[{"r":..,"g":..,"b":..}]` ; `style_id` (style perso Recraft). Vecteur → fichier `.svg`.
- **fal-ai/recraft/v3/image-to-image** (`edit --model recraft`, 0,04 $) — `image_url`, `strength` 0.5, `style`, `colors`, `negative_prompt`.
- **fal-ai/ideogram/v3** (`text`, 0,03 $) — `rendering_speed` TURBO|BALANCED|QUALITY, `style` / `style_preset`, `expand_prompt` true, `negative_prompt`, `color_palette`, `image_urls` (références de style), `style_codes`.
- **openai/gpt-image-2** (`typo`, 0,006 / 0,053 / 0,211 $ selon `quality` low|medium|high à 1024²) — `background` auto|transparent|opaque, dimensions multiples de 16. Tarif ×~2 à 4K.

## Famille `aspect_ratio`
`auto 21:9 16:9 3:2 4:3 5:4 1:1 4:5 3:4 2:3 9:16`.

- **fal-ai/nano-banana-2** (`std`, 0,08 $) et **/edit** (`image_urls` jusqu'à 14) — `resolution` 0.5K|1K|2K|4K (×0,75 / ×1 / ×1,5 / ×2), `thinking_level`, `system_prompt`, `enable_web_search`, `safety_tolerance` 1–6 (4). L'endpoint edit accepte aussi `pdf_url`, `video_url`, `audio_url`.
- **fal-ai/nano-banana-pro** (`pro`, 0,15 $) et **/edit** — mêmes champs, `resolution` 1K|2K|4K.
- **fal-ai/flux-pro/v1.1-ultra** (`ultra`, 0,06 $) — `aspect_ratio` défaut 16:9, `raw` (moins « IA »), `image_url` + `image_prompt_strength` 0.1, `safety_tolerance` (2).

## Édition et outils
- **fal-ai/flux-pro/kontext** (`edit --model kontext`, 0,04 $) — `image_url` (1 seule), `guidance_scale` 3.5, `aspect_ratio`, `safety_tolerance` (2), `output_format` jpeg par défaut (`--format png`).
- **fal-ai/bria/background/remove** (`rembg`, 0,018 $) — `image_url` → `image`.
- **fal-ai/recraft/upscale/crisp** (`upscale`, 0,004 $) — `image_url` → `image`.
- **fal-ai/recraft/vectorize** (`vectorize`, 0,01 $) — `image_url` → SVG.
- **fal-ai/bria/expand** (`run`, 0,04 $) — outpainting : `image_url`, `canvas_size` [W,H], `original_image_location` [x,y], `original_image_size` [w,h], `prompt`.
- **fal-ai/bria/eraser** (`run`) — `image_url`, `mask_url`, `mask_type` manual|automatic.

## Autres endpoints utiles (non testés, voir `price`)
`fal-ai/flux/dev` (0,025 $/MP, LoRA), `fal-ai/flux-krea-lora/stream`, `fal-ai/ideogram/v3/edit`, `fal-ai/bria/fibo` (typographie, données licenciées, 0,04 $), `fal-ai/seedvr/upscale/image`, `fal-ai/birefnet` (détourage alternatif), `fal-ai/kling-video/v2.5-turbo/pro/image-to-video` (vidéo, cher).
