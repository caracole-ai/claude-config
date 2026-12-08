---
name: fal-assets
description: Génération et retouche d'assets graphiques via fal.ai — images, illustrations, logos et icônes en SVG, texte dans l'image, édition par instruction, détourage, upscale, vectorisation. Use when the user asks to generate, create, edit, retouch or vectorize an image, logo, icon, illustration, hero, background, mockup or thumbnail, or mentions fal, fal.ai, nano banana, flux, recraft, ideogram or gpt-image.
---

# fal-assets — assets graphiques via fal.ai

Un script, zéro dépendance (`python3` système suffit) : `${CLAUDE_SKILL_DIR}/scripts/fal_gen.py`.
Clé lue dans `~/.claude/fal-credentials.json` (`api_key`, `budget_usd`) ou `FAL_KEY`. Déjà en place.

## Budget — règle n°1

Compte **prépayé**, pas de recharge automatique : le plafond est `budget_usd` dans `fal-credentials.json` (à réaligner à chaque recharge sur le solde affiché par fal.ai/dashboard). Chaque appel est journalisé avec son coût estimé dans `~/.claude/fal-usage.jsonl` ; le script refuse d'appeler au-delà de `budget_usd` (`--force` pour passer outre). La clé n'est pas admin : pas de solde live, le registre est une estimation. Un `403 User is locked … Exhausted balance` signifie solde à zéro côté fal, à recharger par l'humain.

- `fal_gen.py budget` avant une série de générations.
- **Draft d'abord** : valider composition et prompt avec `--model draft` (0,003 $), puis une seule image avec le modèle final. Jamais `-n` > 2 sans demande explicite.
- Annoncer le coût estimé à l'humain avant tout appel > 0,20 $ (4K, `pro`, `typo` en `high`).
- Une image à la fois, itérer sur le prompt plutôt que multiplier les sorties.

## Choisir le modèle

| Besoin | Commande | Coût / image |
|---|---|---|
| Brouillon, exploration, placeholder | `gen "…" --model draft` (FLUX schnell) | 0,003 $ |
| Image finale polyvalente, photo, scène, mockup | `gen "…"` (défaut `std`, Nano Banana 2) | 0,08 $ (0,5K ×0,75 · 2K ×1,5 · 4K ×2) |
| Qualité max, scène complexe, texte long | `gen "…" --model pro` (Nano Banana Pro) | 0,15 $ |
| **Logo, icône, pictogramme → SVG** | `gen "…" --model vector` (Recraft V3, sortie SVG) | 0,08 $ |
| Illustration flat / éditoriale (raster) | `gen "…" --model illus [--style digital_illustration/…]` | 0,04 $ |
| Texte exact dans l'image, affiche, bannière | `gen "…" --model text` (Ideogram v3) | 0,03 $ |
| Typographie fine, fond transparent natif | `gen "…" --model typo [--arg quality=low\|medium\|high] [--arg background=transparent]` (GPT Image 2) | 0,006 / 0,053 / 0,211 $ |
| Photoréalisme haute résolution 16:9 | `gen "…" --model ultra` (FLUX 1.1 Ultra) | 0,06 $ |
| Édition par instruction, 1 à 14 images de référence (style + sujet) | `edit "…" -i a.png [b.png…]` (défaut `std`) | 0,08 $ |
| Édition locale précise d'une image (garder tout sauf X) | `edit "…" -i a.png --model kontext` (FLUX Kontext pro) | 0,04 $ |
| Détourage, fond transparent | `rembg in.png` (Bria) | 0,018 $ |
| Agrandir net (×2–4) | `upscale in.png` (Recraft crisp) | 0,004 $ |
| PNG/JPG → SVG | `vectorize in.png` (Recraft) | 0,01 $ |
| Tout autre endpoint de fal.ai/explore | `run <endpoint> --json '{…}' [-i f.png]` | voir `price` |

Prix vérifiés le 2026-09-22 via l'API pricing ; `fal_gen.py price <endpoint>` pour l'actuel.

## Commandes

```bash
S=${CLAUDE_SKILL_DIR}/scripts/fal_gen.py
python3 $S gen "flat vector icon of a paper plane, single color #1D4ED8, white background" --model vector -o ./public/icons/plane.svg
python3 $S gen "hero image, …" --ratio 16:9 --size 2K -o ./public/hero.png        # Nano Banana 2, 2K → 0,12 $
python3 $S gen "…" --model draft --ratio 16:9 -n 2                                  # 2 brouillons dans ~/Downloads
python3 $S edit "replace the sky with a dusk gradient, keep everything else" -i photo.jpg --model kontext
python3 $S edit "same character, now waving, same style" -i ref_style.png ref_char.png
python3 $S rembg product.jpg -o product_cut.png
python3 $S schema fal-ai/ideogram/v3          # champs d'entrée réels (OpenAPI), * = requis
python3 $S run fal-ai/bria/expand --json '{"canvas_size":[1920,1080],"prompt":"…"}' -i in.png
python3 $S budget
```

Options communes : `-o` fichier (1 sortie, extension déduite si absente) ou dossier ; défaut `~/Downloads/fal_<modèle>_<horodatage>_<i>.<ext>`. `--ratio` : `1:1 16:9 9:16 4:3 3:4` partout, plus `21:9 3:2 2:3 4:5 5:4` sur Nano Banana / Ultra. `--size` : `WxH` (famille `image_size`, multiples de 16) ou `0.5K|1K|2K|4K` (Nano Banana). `--arg k=v` passe n'importe quel champ du modèle (JSON accepté), répétable. `--seed` pour reproduire. `-v` affiche les logs du runner. Le script affiche `saved:` par fichier puis `cost ≈ … | spent ≈ … / budget`.

Paramètres par modèle (styles Recraft, `rendering_speed` Ideogram, `guidance_scale` Kontext, `colors`…) : `references/models.md`, sinon `schema`.

## Prompter

- Décrire **sujet, style, composition, éclairage, palette** ; pour un asset UI préciser « white background » ou « transparent background », « centered », « no text » si besoin.
- Palette imposée : Recraft accepte `--arg 'colors=[{"r":29,"g":78,"b":216}]'` ; sinon citer les hex dans le prompt.
- Texte dans l'image : entre guillemets dans le prompt, modèles `text` ou `typo` ; les autres écrivent mal.
- Édition : dire ce qui doit **rester** (« keep the composition, lighting and colors ») autant que ce qui change. Kontext = retouche locale fidèle ; `std`/`pro` = recomposition, fusion de références, changement de style.
- Une image de référence de style + une de sujet : `edit` avec `std`, prompt « apply the style of the first image to the second ».

## Après génération

- **Regarder le résultat** (Read sur le PNG/JPG) avant de le livrer ; un SVG se vérifie en l'ouvrant en texte (viewBox, pas de raster embarqué `<image`) ou rendu en PNG via `qlmanage -t -s 256 -o . fichier.svg`.
- SVG Recraft : le bloc `<metadata>…</metadata>` (manifeste C2PA) pèse ~25 % du fichier, le retirer avant intégration. Le style `vector_illustration` de base est détaillé (illustration) ; pour une icône simple, `--style vector_illustration/roundish_flat` ou `/thin` et « simple, few shapes » dans le prompt.
- Les URLs `fal.media` expirent : le script télécharge toujours en local, ne jamais référencer l'URL fal dans un projet.
- Placer l'asset dans le projet (`public/`, `src/assets/`…) selon les conventions existantes, nommer en kebab-case, noter le seed dans le commit si l'asset devra être régénéré.
- Optimiser si le projet a l'outillage (svgo, sharp, squoosh) — ne pas en installer pour ça.

## Limites connues

- Pas de solde live (clé non admin) : registre local estimé. `openai/gpt-image-2` est facturé en unités opaques, estimé sur la grille 1024² par qualité.
- Les fichiers d'entrée passent en data URI base64 : garder les références < 8 Mo, redimensionner avant sinon.
- Modèles vidéo (Kling, Veo, MiniMax H3…) : 0,35 $ et plus par clip, hors périmètre de ce budget sauf demande explicite ; `run` fonctionne quand même. Facturés **à la seconde produite** : le registre compte durée × tarif (durée renvoyée par fal, sinon `duration` demandée, sinon 5 s). Ex. `minimax/h3/image-to-video` 0,05 $/s → 0,25 $ le clip de 5 s.
