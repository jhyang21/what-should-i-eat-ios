#!/bin/sh
# Every quick-sim run behind REPORT.md (provisional numbers; see REPORT.md).
# Run from this folder: sh run_all.sh   (about an hour on 14 processes)
set -e
export PYTHONIOENCODING=utf-8
export WSIE_PROCS=${WSIE_PROCS:-14}
PY="python -I -B"
U=200
D=150
E="baseline personal oracle"

# User families (each a different assumption about people).
$PY exp_life.py fam_default     $U $D default $E cold baseline:rep_off=true
$PY exp_life.py fam_visible_all $U $D visible_share=1.0 $E
$PY exp_life.py fam_hidden_all  $U $D visible_share=0.0 $E
$PY exp_life.py fam_drift       $U $D drift_prob=1.0 $E personal:drift_per_day=0.0
$PY exp_life.py fam_population  $U $D 'taste_sd=0.0,staples=[0,0],routine_slots={}' $E
$PY exp_life.py fam_variety     $U $D 'staples=[0,0],routine_slots={},sat_dish=[2.0,3.0],sat_cuisine=[0.5,1.5]' $E
$PY exp_life.py fam_creature    $U $D 'staples=[3,6],routine_slots={"breakfast":1.0,"lunch":0.8,"dinner":0.4},sat_dish=[0.2,0.8]' $E

# Ablations of the personal engine on the default family.
$PY exp_life.py abl_default $U $D default baseline personal \
  personal:use_rf=false personal:learn_rf=false personal:use_dish=false personal:use_family=false \
  personal:use_taste=false personal:wildcard=\"baseline\" personal:wildcard=\"none\" \
  personal:choice_set_instant=\"catalogue\" personal:choice_set_guided=\"shown\" \
  personal:reject_mode=\"state\" personal:reject_mode=\"strong\"
$PY exp_life.py sig_default $U $D default baseline personal \
  'personal:signal_types=["impression","accepted"]' \
  'personal:signal_types=["impression","confirmedEaten"]' \
  'personal:signal_types=["impression","accepted","confirmedEaten","saved","directions"]' \
  'personal:signal_types=["impression","directions"]'

for f in fam_default fam_visible_all fam_hidden_all fam_drift fam_population fam_variety fam_creature abl_default sig_default; do
  $PY analyse.py $f baseline > /dev/null
done
