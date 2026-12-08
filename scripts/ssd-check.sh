#!/bin/bash
# ssd-check.sh — état du SSD externe monté sur /Volumes/SSD.
#
# Ce disque porte : l'image Docker Desktop, les navigateurs Playwright, attendu/data,
# les projets AUTO-BUILD archivés (voir /Volumes/SSD/README.md).
#
# Piège macOS : si /Volumes/SSD existe comme simple dossier alors que le disque n'est
# pas monté, tout ce qui écrit dedans atterrit sur le disque interne, et le vrai
# disque sera ensuite monté sous « SSD 1 ». Ce script détecte ce cas.
#
# Usage :
#   ssd-check.sh          affiche l'état ; code retour 0 monté, 1 absent, 2 dossier fantôme
#   ssd-check.sh --hook   mode hook SessionStart : JSON, contexte injecté seulement si problème

SSD=/Volumes/SSD

if mount | grep -q " on $SSD "; then
  state=mounted
elif [ -e "$SSD" ]; then
  state=phantom
else
  state=absent
fi

case "$state" in
  mounted)
    msg="SSD monté sur $SSD ($(df -h "$SSD" | awk 'NR==2 {print $4 " libres"}'))."
    code=0 ;;
  absent)
    msg="SSD externe NON MONTÉ : $SSD n'existe pas. Docker Desktop (image sur le SSD), Playwright, attendu/data et les projets AUTO-BUILD archivés sont indisponibles. Ne rien écrire sous $SSD, ne pas lancer Docker ni npx playwright install. Brancher le disque ou : diskutil mount SSD"
    code=1 ;;
  phantom)
    msg="DOSSIER FANTÔME : $SSD existe mais n'est pas un volume monté. Tout ce qui y écrit va sur le disque interne. Corriger : vérifier son contenu (ls -la $SSD), le déplacer ou le supprimer, puis diskutil mount SSD. Ne rien écrire dedans d'ici là."
    code=2 ;;
esac

if [ "${1:-}" = "--hook" ]; then
  if [ "$state" = mounted ]; then
    printf '{}\n'
  else
    jq -n --arg c "[SSD externe] $msg" '{hookSpecificOutput:{hookEventName:"SessionStart",additionalContext:$c}}'
  fi
  exit 0
fi

echo "$msg"
exit $code
