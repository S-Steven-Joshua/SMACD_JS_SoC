#!/bin/bash
# Re-runs the published checks of JS-SoC from a clean clone.
#   bash verification/reproduce.sh          all steps (same as "make reproduce")
#   bash verification/reproduce.sh sim      simulations only
#   bash verification/reproduce.sh layout   checks of the final GDS only
#   bash verification/reproduce.sh equiv-routed | equiv-rtl   formal equivalence, slow
# Needs Linux with bash, git, python3 and Docker. Everything is written to build/.
# The exit code is 0 only if every step that ran has passed.
set -u
WHAT="${1:-all}"
case "$WHAT" in all|sim|layout|equiv-routed|equiv-rtl) ;;
  *) echo "Usage: bash reproduce.sh [all|sim|layout|equiv-routed|equiv-rtl]"; exit 2;; esac

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
B="$ROOT/build"
IMG="ghcr.io/librelane/librelane:3.0.11"
DIGEST="sha256:245c80a357d619aa22c8602f4022616e44750c9a322a6f924d6f0c1f521acdfb"
PDK_COMMIT="e73adb4045731ddec21634146d536380057f6a26"
PDK_DIR="$B/IHP-Open-PDK"
P="$PDK_DIR/ihp-sg13g2"
THREADS="${THREADS:-2}"
mkdir -p "$B/logs"

for t in git python3 docker; do
  command -v "$t" > /dev/null || { echo "Please install $t first."; exit 2; }
done

NAMES=(); RESULTS=(); BAD=0
record() {  # name, 0 if passed, details
  NAMES+=("$1")
  if [ "$2" = 0 ]; then RESULTS+=("PASS  $3"); else RESULTS+=("FAIL  $3"); BAD=1; fi
  echo "    ${RESULTS[-1]}"
}
dk() {  # folder, command: runs in the pinned LibreLane image
  local dir="$1"; shift
  docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp \
    -e PDK_ROOT="$PDK_DIR" -e PDK=ihp-sg13g2 -v "$ROOT:$ROOT" -w "$dir" "$IMG" "$@"
}

echo "==> LibreLane image $IMG"
docker pull -q "$IMG" > /dev/null || { echo "Could not pull the image."; exit 2; }
if ! docker image inspect "$IMG" --format '{{json .RepoDigests}}' | grep -q "$DIGEST"; then
  echo "    WARNING: the image differs from the one we used ($DIGEST)"
fi

get_pdk() {
  [ "$(git -C "$PDK_DIR" rev-parse HEAD 2>/dev/null)" = "$PDK_COMMIT" ] && [ -f "$B/pdk_ready" ] && return 0
  echo "==> IHP Open PDK at $PDK_COMMIT (only the folders needed)"
  mkdir -p "$PDK_DIR"
  git -C "$PDK_DIR" init -q || return 1
  git -C "$PDK_DIR" remote get-url origin > /dev/null 2>&1 \
    || git -C "$PDK_DIR" remote add origin https://github.com/IHP-GmbH/IHP-Open-PDK.git || return 1
  git -C "$PDK_DIR" sparse-checkout init --cone || return 1
  git -C "$PDK_DIR" sparse-checkout set \
    ihp-sg13g2/libs.ref/sg13g2_stdcell/verilog ihp-sg13g2/libs.ref/sg13g2_stdcell/lib \
    ihp-sg13g2/libs.ref/sg13g2_io/verilog ihp-sg13g2/libs.tech/klayout || return 1
  git -C "$PDK_DIR" fetch -q --depth 1 --filter=blob:none origin "$PDK_COMMIT" || return 1
  git -C "$PDK_DIR" checkout -q --detach "$PDK_COMMIT" || return 1
  touch "$B/pdk_ready"
}
get_pdk || { echo "Could not fetch the PDK."; exit 2; }

# Settings for run_gls.sh and run_equiv.sh: use this clone and the published netlists
export JS_TEMPLATE="$ROOT" JS_PDK_REF="$P/libs.ref" JS_MOUNT="$ROOT" JS_ALLOW_BUSY=1
export JS_SYNTH_NETLIST="$ROOT/netlist/synthesized/chip_top.nl.v"
export JS_ROUTED_NETLIST="$ROOT/netlist/routed/chip_top.nl.v"

sims() {
  local d="$B/rtl" t n
  mkdir -p "$d"

  echo "==> RTL simulation: program load, UART, mailbox, PWM and timers"
  dk "$d" iverilog -g2012 -s soc_tb -o soc_tb.vvp "$ROOT/tb/soc_tb.sv" "$ROOT"/src/js_soc/*.sv > "$B/logs/soc_tb.txt" 2>&1 \
    && dk "$d" vvp -n soc_tb.vvp >> "$B/logs/soc_tb.txt" 2>&1
  n="$(grep -c '^PASS' "$B/logs/soc_tb.txt")"
  [ "$n" = 6 ] && grep -q "ALL TESTS PASSED" "$B/logs/soc_tb.txt" && ! grep -q "FAIL" "$B/logs/soc_tb.txt"
  record "RTL simulation" $? "$n of 6 checks"

  echo "==> Store queue limits, boot time and instruction test"
  : > "$B/logs/bounds.txt"
  if dk "$d" iverilog -g2012 -s tb -o bounds.vvp "$ROOT/tb/tb_updated_v3.sv" "$ROOT"/src/js_soc/*.sv > "$B/logs/bounds_build.txt" 2>&1; then
    for t in 1 2 4 5 6; do
      echo "=== test $t" >> "$B/logs/bounds.txt"
      dk "$d" vvp -n bounds.vvp "+test=$t" >> "$B/logs/bounds.txt" 2> /dev/null
    done
  fi
  # The $finish lines contain a path, and the BNE line an arbitrary register value
  clean() { tr -d '\r' < "$1" | grep -vE '\$finish|^BNE|^[[:space:]]*$'; }
  clean "$ROOT/reports/simulation/bounds.txt" > "$d/expected.txt"
  clean "$B/logs/bounds.txt" > "$d/measured.txt"
  diff "$d/expected.txt" "$d/measured.txt" > "$B/logs/bounds_diff.txt" && [ -s "$d/measured.txt" ]
  record "Limits in the paper" $? "compared with reports/simulation/bounds.txt"

  echo "==> Synthesized netlist simulation, 3 start states (the slowest simulation)"
  JS_WORK="$B/gls_synth" bash "$ROOT/verification/run_gls.sh" synth > "$B/logs/gls_synth.txt" 2>&1
  grep -q "^SYNTH NETLIST SIMULATION PASSED" "$B/logs/gls_synth.txt"
  record "Synthesized netlist simulation" $? "$(grep -c '^Outputs match RTL' "$B/logs/gls_synth.txt") of 3 runs match the RTL"
}

klayout_check() {  # name, rule deck, report name, extra options
  local name="$1" deck="$2" out="$3" n; shift 3
  echo "==> $name"
  rm -f "$B/layout/$out.lyrdb"
  dk "$B/layout" klayout -b -zz -r "$deck" -rd input="$B/layout/chip_top.gds" -rd topcell=chip_top \
    -rd report="$B/layout/$out.lyrdb" "$@" > "$B/logs/$out.txt" 2>&1
  local rc=$?
  if [ "$rc" != 0 ] || ! grep -q "</report-database>" "$B/layout/$out.lyrdb" 2> /dev/null; then
    tail -n 5 "$B/logs/$out.txt"; record "$name" 1 "KLayout stopped, exit code $rc"; return
  fi
  n="$(grep -c '<item>' "$B/layout/$out.lyrdb")"
  [ "$n" = 0 ]; record "$name" $? "$n errors"
}

layout() {
  local deck="$P/libs.tech/klayout/tech/drc"
  mkdir -p "$B/layout"
  echo "==> Final GDS"
  python3 - "$ROOT/gds/chip_top.gds.gz" "$B/layout/chip_top.gds" <<'EOF'
import gzip, shutil, sys
with gzip.open(sys.argv[1]) as a, open(sys.argv[2], "wb") as b:
    shutil.copyfileobj(a, b)
EOF
  (cd "$B/layout" && tr -d '\r' < "$ROOT/gds/chip_top.gds.sha256" | sha256sum -c - > "$B/logs/checksum.txt" 2>&1)
  local rc=$?
  record "GDS checksum" $rc "gds/chip_top.gds.sha256"
  [ "$rc" = 0 ] || return
  # Same options as librelane/config_signoff.yaml
  klayout_check "KLayout density" "$deck/rule_decks/density.drc" density -rd threads="$THREADS"
  klayout_check "KLayout antenna" "$deck/rule_decks/antenna.drc" antenna
  klayout_check "KLayout DRC" "$deck/ihp-sg13g2.drc" drc \
    -rd no_recommended=true -rd run_mode=deep -rd threads="$THREADS"
}

equiv() {  # rtl or routed
  echo "==> Formal equivalence ($1). This can take hours."
  JS_WORK="$B/equiv_$1" bash "$ROOT/verification/run_equiv.sh" "$1" 2>&1 | tee "$B/logs/equiv_$1.txt"
  grep -q "^EQUIVALENCE ($1) PASSED" "$B/logs/equiv_$1.txt"
  record "Equivalence ($1)" $? "$(grep 'Of those cells' "$B/logs/equiv_$1.txt" | tail -n 1 | sed 's/^ *//')"
}

case "$WHAT" in
  all) sims; layout;;
  sim) sims;;
  layout) layout;;
  equiv-routed) equiv routed;;
  equiv-rtl) equiv rtl;;
esac

{
  echo
  echo "JS-SoC, results of this run"
  for i in "${!NAMES[@]}"; do printf '  %-32s %s\n' "${NAMES[$i]}" "${RESULTS[$i]}"; done
  if [ "$BAD" = 0 ]; then echo "REPRODUCED"; else echo "NOT REPRODUCED, see build/logs/"; fi
} | tee "$B/summary.txt"
exit "$BAD"
