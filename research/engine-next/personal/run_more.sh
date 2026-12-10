#!/bin/sh
# Second batch behind the report (provisional, quick sim): the shipped taste
# formula's parts one at a time, the early-session probe, the scale probe and
# the timing probe. Run from this folder after run_all.sh: sh run_more.sh
set -e
export PYTHONIOENCODING=utf-8
export WSIE_PROCS=${WSIE_PROCS:-14}
PY="python -I -B"
U=200
D=150

$PY exp_life.py diag_baseline $U $D default baseline cold baseline:taste_off=true baseline:rep_off=true \
  baseline:feature_sum=true baseline:impressions_in_den=false 'baseline:taste_scale=3.0,clip=3.6' \
  'baseline:feature_sum=true,rep_off=true' 'baseline:n0=0.5,feature_sum=true,rep_off=true' personal

# First sessions only (do no harm first): 400 people, 14 days.
$PY exp_life.py early_default 400 14 default baseline personal \
  'personal:rf_prior=[["rf_freq",0.0,0.5],["rf_slot",0.0,0.6],["rf_recent",-1.0,0.6],["rf_cuisine",-0.3,0.4]]' \
  personal:use_rf=false personal:use_dish=false 'personal:choice_set_guided="shown"' personal:lambda_shown=0.0 \
  personal:use_taste=false

# The failure case: people with no stable taste of their own.
POP='taste_sd=0.0,staples=[0,0],routine_slots={}'
$PY exp_life.py pop_probe $U $D "$POP" baseline personal personal:use_rf=false \
  'personal:rf_prior=[["rf_freq",0.0,0.5],["rf_slot",0.0,0.6],["rf_recent",-1.0,0.6],["rf_cuisine",-0.3,0.4]]' \
  personal:use_dish=false personal:use_taste=false 'personal:choice_set_guided="shown"' \
  'personal:sd_cuisine=0.3,sd_family=0.25,sd_format=0.2,sd_protein=0.2,sd_attr=0.1,sd_dish=0.3'

for f in diag_baseline early_default pop_probe; do
  $PY analyse.py $f baseline > /dev/null
done
$PY exp_scale.py > /dev/null
$PY bench_time.py > /dev/null
