#!/bin/sh
# Assemble les 9 fichiers 01_...sql à 09_...sql en un seul : install_all.sql
cd "$(dirname "$0")" || exit 1
{
  echo "-- ====================================================================="
  echo "--  FOURRIÈRE DE BELLE ROCHE — INSTALLATION COMPLÈTE DE LA BASE"
  echo "--  À coller en une seule fois dans Supabase > SQL Editor > New query > Run."
  echo "--  Sans danger sur une base existante : vos données sont conservées."
  echo "-- ====================================================================="
  echo
  for f in 01_tables 02_functions_core 03_functions_app 04_promo_codes 05_extras 06_discord 07_security 08_storage_realtime 09_forces_partenaires; do
    echo "-- >>>>>>>>>> $f.sql"
    cat "$f.sql"
    echo
  done
  echo "-- Recharge le cache de l'API pour qu'elle voie les nouvelles fonctions"
  echo "notify pgrst, 'reload schema';"
} > install_all.sql
echo "install_all.sql : $(wc -c < install_all.sql) octets"
