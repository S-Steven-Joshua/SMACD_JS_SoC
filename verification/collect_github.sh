#!/bin/bash
# Copies the files for the GitHub repository into ~/JS_SOC_github.
# It only reads the run folders and never changes them.
#   bash collect_github.sh
T="$HOME/ASIC/SMACD/ihp-sg13-librelane-template"
L="$T/librelane"
R="$L/runs"
OUT="$HOME/JS_SOC_github"
[ -d "$R" ] || { echo "MISSING FOLDER: $R"; exit 1; }
[ ! -e "$OUT" ] || { echo "$OUT already exists. Rename it first, then run this again."; exit 1; }
BAD=0

put() {  # destination folder, then files
  local d="$OUT/$1" f n=0
  shift
  mkdir -p "$d"
  for f in "$@"; do
    [ -f "$f" ] || continue
    if cp "$f" "$d/"; then n=$((n + 1)); else echo "CANNOT READ: $f"; BAD=1; fi
  done
  if [ "$n" = 0 ]; then echo "MISSING  ${d#"$OUT"/}: $1"; BAD=1
  else echo "OK       ${d#"$OUT"/}: $n file(s)"; fi
}
step() {  # run, step name: the last folder of that step
  ls -d "$R/$1"/*-"$2" 2>/dev/null | tail -n 1
}

# RTL and flow configuration
mkdir -p "$OUT"
if cp -r "$T/src" "$OUT/src"; then echo "OK       src"; else BAD=1; fi
put librelane "$L"/*.yaml "$L"/*.json "$L"/*.sdc "$L"/*.tcl
put librelane/fill "$L"/fill/*.lym "$L"/fill/*.py "$L"/fill/*.drc "$L"/fill/*.sh

# Netlists: synthesized (run 2) and routed (final run)
put netlist/synthesized "$(step JS_SOC_FULL_GDS_2 yosys-synthesis)/chip_top.nl.v"
put netlist/routed "$R/JS_SOC_FINAL/final/nl/chip_top.nl.v"

# Sign-off reports
S=JS_SOC_SIGNOFF
put reports/signoff "$(step $S misc-reportmanufacturability)/manufacturability.rpt" "$R/$S/final/metrics.json"
put reports/drc_klayout "$(step $S klayout-drc)"/reports/*
put reports/drc_magic "$(step $S magic-drc)/reports/drc.magic.rpt"
put reports/density "$(step $S klayout-density)"/reports/* "$(step $S klayout-density)/klayout-density.log"
put reports/lvs "$(step $S netgen-lvs)"/reports/*

# Timing and power (run 4)
STA="$(step JS_SOC_FULL_GDS_4 openroad-stapostpnr)"
put reports/timing "$STA/summary.rpt"
for c in nom_slow_1p08V_125C nom_typ_1p20V_25C nom_fast_1p32V_m40C; do
  put "reports/timing/$c" "$STA/$c/power.rpt" "$STA/$c/violator_list.rpt"
done

# Simulation, equivalence and PDK check
put reports/simulation "$HOME/gls_synth.txt" "$HOME/gls_routed.txt"
put reports/equivalence "$HOME/equiv_routed.txt"
put reports/pdk "$HOME/pdk_check.txt"

# Final layout, compressed
mkdir -p "$OUT/gds"
if gzip -c "$L/fill/final/chip_top.gds" > "$OUT/gds/chip_top.gds.gz" && gzip -t "$OUT/gds/chip_top.gds.gz"; then
  echo "OK       gds"
  (cd "$L/fill/final" && sha256sum chip_top.gds) > "$OUT/gds/chip_top.gds.sha256"
else
  echo "FAILED   gds"; BAD=1
fi

echo
echo "Folder sizes:"
du -sh "$OUT"/* "$OUT"
echo "Files over 25 MB (too big for uploading in the browser):"
find "$OUT" -type f -size +25M -exec ls -lh {} +
if [ "$BAD" = 0 ]; then echo "COLLECTED: $OUT"; else echo "COLLECTED WITH PROBLEMS: see the lines above"; fi
