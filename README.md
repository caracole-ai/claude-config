# claude-config

Ma configuration globale de [Claude Code](https://claude.com/claude-code), telle qu'elle tourne dans `~/.claude` : les instructions que Claude lit à chaque session, et les hooks qui vérifient par du code que ces instructions sont suivies.

À lire en premier : [`CLAUDE.md`](CLAUDE.md).

## Le principe

Une consigne écrite dans `CLAUDE.md` peut être oubliée par le modèle en cours de session. Les règles qui comptent sont donc doublées d'un hook, qui s'exécute à chaque fois : il bloque l'appel, renvoie le tour ou injecte un rappel. Les seuils et les listes vivent le plus souvent dans un fichier `.json` à côté du script, et la plupart des hooks ont leur fichier de tests (`*-tests.sh`).

## Instructions et câblage

| Fichier | Rôle |
| --- | --- |
| [`CLAUDE.md`](CLAUDE.md) | Instructions globales : Definition of Done, économie de contexte, règles de code, planification, déploiement et vérification. |
| [`settings.json`](settings.json) | Branchement des hooks sur les événements de Claude Code, permissions, réglages par modèle. |

## Hooks

| Hook | Événement | Ce qu'il fait |
| --- | --- | --- |
| [`hooks/guard.py`](hooks/guard.py) | PreToolUse | Refuse les actions irréversibles, y compris quand les confirmations sont désactivées : `rm` récursif sur un dossier protégé, force-push ou suppression d'une branche protégée, `reset --hard`, écrasement d'un `.env` ou d'un fichier de credentials. Règles dans `guard-rules.json`. |
| [`scripts/dod-snapshot.py`](scripts/dod-snapshot.py) et [`scripts/dod-check.py`](scripts/dod-check.py) | UserPromptSubmit, Stop | Definition of Done. Une empreinte git est prise au prompt et recomparée en fin de tour. Si quelque chose a changé et que la réponse ne nomme pas ce qui a été vérifié et ce qui ne l'a pas été, le tour est renvoyé. |
| [`hooks/typecheck.py`](hooks/typecheck.py) | Stop, chargé par `dod-check.py` | Lance le script `typecheck` du projet sur les fichiers édités et signale les erreurs de types nouvelles. |
| [`hooks/edit-check.py`](hooks/edit-check.py) | PostToolUse (Edit, Write) | Lint le fichier écrit avec le linter du projet, et signale dans le texte ajouté les fallbacks silencieux de variables d'environnement et les URL locales en dur. Informatif, jamais bloquant. |
| [`hooks/agent-rules.py`](hooks/agent-rules.py) | SubagentStart | Injecte un condensé des règles dans chaque sous-agent, qui ne lit pas `CLAUDE.md`. Deux condensés : lecture seule ou avec écriture. |
| [`hooks/projets-proches.py`](hooks/projets-proches.py) | UserPromptSubmit | Sur les premiers prompts d'un projet naissant, demande un listing de ce qui existe déjà avant de construire. |
| [`hooks/repo-collab.py`](hooks/repo-collab.py) | PostToolUse | Invite un collaborateur sur chaque dépôt GitHub créé pendant la session. |
| [`hooks/cognitive-posture.sh`](hooks/cognitive-posture.sh) | SessionStart | Injecte une fois par session une directive d'anticipation des effets de bord. |
| [`hooks/rtk-rewrite.sh`](hooks/rtk-rewrite.sh) | PreToolUse (Bash) | Délègue à RTK la réécriture des commandes shell, pour filtrer leurs sorties avant qu'elles n'entrent dans le contexte. Hook fourni par RTK. |

## Scripts

| Script | Ce qu'il fait |
| --- | --- |
| [`scripts/secret-scan.py`](scripts/secret-scan.py) | Hook git pre-commit : bloque un commit dont les lignes ajoutées contiennent une clé d'API, un jeton ou une clé privée. `--history` audite tout l'historique. |
| [`scripts/browser-reaper.py`](scripts/browser-reaper.py) | Agent launchd : ferme les navigateurs headless ou pilotés restés inactifs. Le navigateur de l'utilisateur n'est jamais visé. |
| [`scripts/ssd-check.sh`](scripts/ssd-check.sh) | Vérifie au démarrage de session que le disque externe des projets est bien monté. |
| [`scripts/free-caches.sh`](scripts/free-caches.sh) | Purge une liste fixe de caches réinstallables. |
| [`scripts/publish-config.sh`](scripts/publish-config.sh) | Produit ce dépôt : export par liste blanche depuis `~/.claude`. |

## Le reste

- [`skills/fal-assets/`](skills/fal-assets/) : skill maison de génération et de retouche d'assets graphiques via fal.ai.
- [`plugins/`](plugins/) : liste des plugins installés et de leurs marketplaces.

## Ce qui n'est pas ici

Ce dépôt est un export de la configuration seule. Les mémoires de projets, les sessions et les identifiants restent hors du dépôt.
