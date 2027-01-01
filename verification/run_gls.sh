#!/bin/bash
# Netlist simulation of JS-SoC. chip_tb.v must be in the same folder.
#   bash run_gls.sh synth    RTL, then the synthesized netlist (no wire or cell delays)
#   bash run_gls.sh routed   RTL, then the routed netlist with SDF delays, slow and fast corner
# Each netlist run is compared with the RTL run on every clock cycle.
MODE="$1"
case "$MODE" in synth|routed) ;; *) echo "Usage: bash run_gls.sh synth|routed"; exit 1;; esac
[ -n "${JS_ALLOW_BUSY:-}" ] || [ -z "$(docker ps -q)" ] || { echo "Another docker job is still running. Stopping."; exit 1; }

HERE="$(cd "$(dirname "$0")" && pwd)"
# The defaults are the folders on our machine. reproduce.sh sets the JS_ variables.
T="${JS_TEMPLATE:-$HOME/ASIC/SMACD/ihp-sg13-librelane-template}"
REF="${JS_PDK_REF:-$HOME/ASIC/SMACD/ihp-pdk-overlay/ihp-sg13g2/libs.ref}"
F="$T/librelane/runs/JS_SOC_FINAL/final"
W="${JS_WORK:-$HOME/JS_SOC_gls/$MODE}"
mkdir -p "$W" && cd "$W" || exit 1
rm -f ./*.log ./*.txt ./*.vvp ./*.sdf ./nl_*.v

STD="$REF/sg13g2_stdcell/verilog/sg13g2_stdcell.v"
UDP="$REF/sg13g2_stdcell/verilog/sg13g2_udp.v"
IO="$REF/sg13g2_io/verilog/sg13g2_io.v"
NEED=("$HERE/chip_tb.v" "$STD" "$UDP" "$IO" "$T/src/chip_top.sv")
if [ "$MODE" = synth ]; then
  NL="${JS_SYNTH_NETLIST:-$(ls "$T"/librelane/runs/JS_SOC_FULL_GDS_2/*-yosys-synthesis/chip_top.nl.v 2>/dev/null | tail -n 1)}"
  NEED+=("$NL")
else
  NL="$F/nl/chip_top.nl.v"
  SLOW="$(find "$F/sdf" -name '*nom_slow_1p08V_125C*.sdf' | head -n 1)"
  FAST="$(find "$F/sdf" -name '*nom_fast_1p32V_m40C*.sdf' | head -n 1)"
  BOND="$(find "$T/ip/sg13g2_bondpad_70x70_novias" -name '*.v' | head -n 1)"
  NEED+=("$NL" "$SLOW" "$FAST")
fi
for x in "${NEED[@]}"; do [ -f "$x" ] || { echo "MISSING FILE: '$x'"; exit 1; }; done
echo "Netlist: $NL"
cp "$HERE/chip_tb.v" "$W/"

# Simulation copy of the cell models:
# - the delayed_* signals of the timing checks are connected directly, because
#   Icarus 12 does not create them. Icarus runs no timing checks; setup and hold
#   are covered by static timing analysis.
# - flip-flops start with a known value (FF_INIT: 0, 1, or 2 for random) instead
#   of x. The queue, data memory and registers have no reset, and gate models let
#   their x spread through logic that blocks any real 0 or 1.
# - synth mode adds 0.1 ns to each flip-flop, to avoid races at zero delay.
python3 - "$STD" stdcell_sim.v "$MODE" <<'EOF' || exit 1
import re, sys
s = open(sys.argv[1]).read()
def wires(m):
    names = [n.strip() for n in m.group(1).split(",")]
    return " ".join(f"wire {n} = {n[len('delayed_'):]};" for n in names)
s, n = re.subn(r"wire\s+(delayed_\w+(?:\s*,\s*delayed_\w+)*)\s*;", wires, s)
s, k = re.subn(r"(?m)^\s*\$(?:setuphold|recrem|width)\b[^;]*;", "", s)
s = s.replace("`timescale 1ns/10ps", "`timescale 1ns/1ps")
assert n > 0, "no delayed signals found, check the cell models"
s, d = re.subn(r"(?m)^(\s*)ihp_dff_r\s*\(", r"\1sim_dff_r u_ff (", s)
assert d > 0, "no flip-flops found, check the cell models"
s += """
module sim_dff_r (output reg q, input v, clk, d, r, xcr);
  initial q = (`FF_INIT == 2) ? $urandom : `FF_INIT;
  always @(posedge clk or posedge r)
    if (r) q <= #(DLY) 1'b0; else q <= #(DLY) d;
endmodule
""".replace("DLY", "0.1" if sys.argv[3] == "synth" else "0")
open(sys.argv[2], "w").write(s)
print(f"Cell models prepared: {n} delayed groups, {k} timing checks removed, {d} flip-flop models")
EOF

# Routed mode: prepare the netlist and SDF for each corner. This Icarus version
# crashes on cell names with dots, can lose signal values when it adds wire delays
# (INTERCONNECT) and ignores conditional cell delays (COND). So:
# - each wire delay from the SDF becomes a delayed assign in a copy of the netlist
# - cell delays (IOPATH) stay in the SDF; where a delay depends on other inputs, the
#   slow corner takes the largest value and the fast corner the smallest
# - filler, decap and antenna cells are left out, as they have no logic function
prepare() {  # corner name, SDF file, index in min:typ:max
python3 - "$NL" "$2" "$3" "nl_$1.v" "$1.sdf" <<'EOF'
import re, sys
nl, sdf, idx, nl_out, sdf_out = sys.argv[1:]
idx = int(idx); worst = max if idx == 2 else min
plain = lambda name: re.sub(r"\W", "_", name)
unescape = lambda name: re.sub(r"\\(.)", r"\1", name)
def values(text):
    out = []
    for v in re.findall(r"\(([-+\d.eE:]*)\)", text):
        p = v.split(":")
        v = p[idx] if len(p) == 3 else p[0]
        out.append(max(0.0, float(v)) if v else None)
    return out

wires, cells, order = {}, {}, []
div, ctype, inst, ports, top_max, cond = ".", "", "", 0, 0.0, 0
for line in open(sdf):
    s = line.strip()
    if s.startswith("(INTERCONNECT"):
        _, src, dst, rest = s.split(None, 3)
        v = values(rest)
        d = [x or 0.0 for x in v]
        d = (d[0], d[1] if len(d) > 1 else d[0])
        m = re.match(r"(.+)(?<!\\)" + re.escape(div) + r"(\w+)$", dst)
        if m: wires[unescape(m.group(1)), m.group(2)] = d
        else: ports += 1; top_max = max(top_max, *d)
    elif "(IOPATH" in s:
        m = re.search(r"\(IOPATH\s+(\([^)]*\)|\S+)\s+(\S+)\s+(.*)", s)
        v = values(m.group(3)); key = (m.group(1), m.group(2))
        paths = cells[inst][1]
        if key in paths:
            cond += 1; old = paths[key]
            n = max(len(old), len(v)); old += [None] * (n - len(old)); v += [None] * (n - len(v))
            v = [worst(a, b) if a is not None and b is not None else (b if a is None else a) for a, b in zip(old, v)]
        paths[key] = v
    elif s.startswith("(DIVIDER"): div = s.split()[1].rstrip(")")
    elif s.startswith("(TIMESCALE"): assert "1ns" in s, "unexpected SDF time unit: " + s
    elif s.startswith("(CELLTYPE"): ctype = s.split('"')[1]
    elif s.startswith("(INSTANCE"):
        inst = unescape(s[len("(INSTANCE"):].strip().rstrip(")").strip())
        cells[inst] = (ctype, {})

used, skipped, big, seen = 0, 0, 0.0, set()
DROP = re.compile(r"sg13g2_(fill|decap|antennanp)")
def fix(m):
    global used, skipped, big
    ctype, name, body = m.group(1), m.group(2).strip().lstrip("\\"), m.group(3)
    if DROP.match(ctype):
        for k in [k for k in wires if k[0] == name] if ctype.startswith("sg13g2_ant") else []:
            del wires[k]; skipped += 1
        return ""
    assert plain(name) not in seen, "duplicate name " + name
    seen.add(plain(name))
    pre = []
    def pin(p):
        global used, skipped, big
        port, net = p.group(1), p.group(2)
        d = wires.pop((name, port), None)
        if d is None or not net.strip(): return p.group(0)
        if port == "pad" and ctype != "sg13g2_IOPadIn": skipped += 1; return p.group(0)
        used += 1; big = max(big, *d)
        if max(d) < 0.0005: return p.group(0)
        w = f"wdly_{used}"
        pre.append(f" wire {w}; assign #({d[0]:.4f}, {d[1]:.4f}) {w} = {net} ;\n")
        return f".{port}({w})"
    body = re.sub(r"\.(\w+)\s*\(((?:\\\S+\s|[^()\\])*)\)", pin, body)
    return "\n" + "".join(pre) + f" {ctype} {plain(name)} ({body});"
text = open(nl).read()
text = re.sub(r"(?ms)^\s*((?:sg13g2_|bondpad)\w+)\s+(\\\S+\s|\w+)\s*\((.*?)\);", fix, text)
open(nl_out, "w").write("`timescale 1ns/1ps\n" + text)

n = 0
with open(sdf_out, "w") as f:
    f.write('(DELAYFILE\n (SDFVERSION "3.0")\n (DIVIDER .)\n (TIMESCALE 1 ns)\n')
    for name, (ctype, paths) in cells.items():
        if not paths or DROP.match(ctype): continue
        assert plain(name) in seen, "SDF cell is not in the netlist: " + name
        f.write(f' (CELL\n  (CELLTYPE "{ctype}")\n  (INSTANCE {plain(name)})\n  (DELAY\n   (ABSOLUTE\n')
        for (a, b), v in paths.items():
            while len(v) not in (1, 2, 3, 6, 12): v.append(None)
            f.write(f"    (IOPATH {a} {b} " + " ".join("()" if x is None else f"({x:.4f}:{x:.4f}:{x:.4f})" for x in v) + ")\n")
            n += 1
        f.write("   )\n  )\n )\n")
    f.write(")\n")
print(f"{sdf_out}: {used} wire delays (largest {big:.3f} ns), {n} cell delays, {cond} conditional values merged")
print(f"  left out: {ports} chip-pin wires (largest {top_max:.3f} ns), {skipped} on antenna cells or bidirectional pads")
if wires: print(f"  NOT MATCHED: {len(wires)} wire delays, for example {list(wires)[:3]}")
assert used > 0 and n > 0 and len(wires) <= 0.01 * used, "SDF and netlist do not match"
EOF
}
sed 's#1ns/10ps#1ns/1ps#' "$IO" > io_sim.v
if [ "$MODE" = routed ]; then
  prepare slow "$SLOW" 2 || exit 1
  prepare fast "$FAST" 0 || exit 1
fi

# Icarus from the LibreLane image
RUN=(docker run --rm --memory=4g --user "$(id -u):$(id -g)" -e HOME=/tmp
     -v "$HOME:$HOME" ${JS_MOUNT:+-v "$JS_MOUNT:$JS_MOUNT"} -w "$W" ghcr.io/librelane/librelane:3.0.11)
"${RUN[@]}" iverilog -V 2>/dev/null | head -n 1

echo "=== RTL"
"${RUN[@]}" iverilog -g2012 -DPAD_sg13g2_io -s chip_tb -o rtl.vvp chip_tb.v \
  "$T/src/chip_top.sv" "$T/src/chip_core.sv" "$T"/src/js_soc/*.sv "$IO" > rtl_build.log 2>&1 \
  || { echo "RTL BUILD FAILED"; tail -n 20 rtl_build.log; exit 1; }
"${RUN[@]}" vvp -n rtl.vvp +trace=rtl_trace.txt +vcd=rtl.vcd > rtl.log 2>&1
grep -E "PASS|FAIL|Word|Cycles|DELAY|Program" rtl.log
grep -q "ALL TESTS PASSED" rtl.log || { echo "RTL test failed, stopping."; tail -n 5 rtl.log; exit 1; }

sim() {  # name, then extra iverilog options and files
  local n="$1" net="$NL"; shift
  [ -f "nl_$n.v" ] && net="nl_$n.v"
  "${RUN[@]}" iverilog -g2012 -s chip_tb -o "$n.vvp" "$@" \
    chip_tb.v "$net" stdcell_sim.v "$UDP" io_sim.v > "${n}_build.log" 2>&1 \
    || { echo "BUILD FAILED" > "$n.log"; tail -n 20 "${n}_build.log" >> "$n.log"; return; }
  "${RUN[@]}" vvp -n "$n.vvp" "+trace=${n}_trace.txt" "+vcd=$n.vcd" > "$n.log" 2>&1
}
if [ "$MODE" = synth ]; then
  echo "=== Synthesized netlist"
  LIST="start0 start1 random"
  echo "Flip-flops start as all 0";  sim start0 -DFF_INIT=0
  echo "Flip-flops start as all 1";  sim start1 -DFF_INIT=1
  echo "Flip-flops start as random"; sim random -DFF_INIT=2
else
  echo "=== Routed netlist with SDF (slow and fast corner, running together)"
  LIST="slow fast"
  sim slow -DFF_INIT=2 -gspecify -Tmax -DSDF_FILE="\"slow.sdf\"" ${BOND:+"$BOND"} & A=$!
  sim fast -DFF_INIT=2 -gspecify -Tmin -DSDF_FILE="\"fast.sdf\"" ${BOND:+"$BOND"} & B=$!
  wait $A $B
fi

OK=1
for c in $LIST; do
  echo "--- $c"
  grep -vE "SDF|not supported" "$c.log" | tail -n 16
  grep -q "ALL TESTS PASSED" "$c.log" || OK=0
  if [ "$MODE" = routed ]; then
    echo "SDF errors: $(grep -c 'SDF ERROR' "$c.log")"; grep 'SDF ERROR' "$c.log" | head -n 3
    D="$(awk '/CLOCK_TO_PAD_DELAY_NS/ {print $2}' "$c.log")"
    if awk -v d="${D:-0}" 'BEGIN {exit !(d > 0)}'; then echo "SDF delays applied: yes ($D ns clock to PWM pad)"
    else echo "SDF delays applied: NO"; OK=0; fi
  fi
  if [ -s "${c}_trace.txt" ] && cmp -s rtl_trace.txt "${c}_trace.txt"; then
    echo "Outputs match RTL in all $(wc -l < rtl_trace.txt) cycles"
  else echo "OUTPUTS DIFFER FROM RTL"; cmp rtl_trace.txt "${c}_trace.txt"; OK=0; fi
done
NAME="$(echo "$MODE" | tr a-z A-Z)"
if [ $OK = 1 ]; then echo "$NAME NETLIST SIMULATION PASSED"; else echo "$NAME NETLIST SIMULATION NOT PASSED"; exit 1; fi
