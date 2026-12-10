#!/bin/sh
# Third batch (provisional quick-sim numbers): the do-no-harm mixture
# (mix=true) and the candidate design (mix plus the current engine's
# wildcard rule) on every user family, appended to the earlier result files
# with the same users, days, family and seed. Then the timing probe again.
# Run from this folder after run_all.sh and run_more.sh: sh run_v2.sh
set -e
export PYTHONIOENCODING=utf-8
export WSIE_PROCS=${WSIE_PROCS:-14}
PY="python -I -B"
U=200
D=150
V="personal:mix=true personal:mix=true,wildcard=\"baseline\""

$PY exp_life.py fam_default     $U $D default $V
$PY exp_life.py fam_visible_all $U $D visible_share=1.0 $V
$PY exp_life.py fam_hidden_all  $U $D visible_share=0.0 $V
$PY exp_life.py fam_drift       $U $D drift_prob=1.0 $V
$PY exp_life.py fam_population  $U $D 'taste_sd=0.0,staples=[0,0],routine_slots={}' $V
$PY exp_life.py fam_variety     $U $D 'staples=[0,0],routine_slots={},sat_dish=[2.0,3.0],sat_cuisine=[0.5,1.5]' $V
$PY exp_life.py fam_creature    $U $D 'staples=[3,6],routine_slots={"breakfast":1.0,"lunch":0.8,"dinner":0.4},sat_dish=[0.2,0.8]' $V
$PY exp_life.py early_default   400 14 default $V

for f in fam_default fam_visible_all fam_hidden_all fam_drift fam_population fam_variety fam_creature early_default; do
  $PY analyse.py $f baseline > /dev/null
done
$PY bench_time.py > /dev/null
