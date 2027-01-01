#!/bin/bash
# Formal equivalence checks with Yosys.
#   bash run_equiv.sh rtl      RTL vs synthesized netlist
#   bash run_equiv.sh routed   synthesized netlist vs routed netlist
#
# Method: flip-flops and nets are paired by name. Yosys then proves by induction
# that if all pairs are equal in one clock cycle, they are equal in the next one.
# PASSED means every pair was proven.
#
# What is not covered:
#  - Both designs are assumed to start from the same register contents.
#  - "rtl" mode holds from the first reset onwards. Three facts about the RTL are
#    proven first (true after one reset cycle, and never lost again) and then used:
#    the unused upper 24 bits of the peripheral status word are 0, the bus
#    controller is in exactly one state, and it selects at most one peripheral.
#  - In "rtl" mode, Yosys also re-encodes the RTL state machines (pass "fsm"),
#    as synthesis did, so that registers match by name. That step is not checked.
#  - Timing is not checked. The clock is only checked for connection and polarity
#    (every flip-flop clock must trace back to the clock pad without inversion).
MODE="$1"
case "$MODE" in rtl|routed) ;; *) echo "Usage: bash run_equiv.sh rtl|routed"; exit 1;; esac
[ -n "${JS_ALLOW_BUSY:-}" ] || [ -z "$(docker ps -q)" ] || { echo "Another docker job is still running. Stopping."; exit 1; }

# The defaults are the folders on our machine. reproduce.sh sets the JS_ variables.
T="${JS_TEMPLATE:-$HOME/ASIC/SMACD/ihp-sg13-librelane-template}"
REF="${JS_PDK_REF:-$HOME/ASIC/SMACD/ihp-pdk-overlay/ihp-sg13g2/libs.ref}"
SYN="${JS_SYNTH_NETLIST:-$(ls "$T"/librelane/runs/JS_SOC_FULL_GDS_2/*-yosys-synthesis/chip_top.nl.v 2>/dev/null | tail -n 1)}"
PNR="${JS_ROUTED_NETLIST:-$T/librelane/runs/JS_SOC_FINAL/final/nl/chip_top.nl.v}"
LIB="$REF/sg13g2_stdcell/lib/sg13g2_stdcell_typ_1p20V_25C.lib"
IO="$REF/sg13g2_io/verilog/sg13g2_io.v"
for x in "$SYN" "$PNR" "$LIB" "$IO" "$T/src/chip_top.sv"; do
  [ -f "$x" ] || { echo "MISSING FILE: '$x'"; exit 1; }
done
W="${JS_WORK:-$HOME/JS_SOC_equiv/$MODE}"
mkdir -p "$W" && cd "$W" || exit 1
rm -f ./*.log ./*.ys ./*.il ./*_eq.v ./convert.py

cat > convert.py <<'PYEOF'
# Rewrites a gate-level netlist with Yosys primitive gates, using the cell
# functions in the Liberty file. Reading the cells through Liberty instead renames
# every net after a cell pin, and Yosys then fails to join the paired nets.
#   convert.py netlist NETLIST LIB PREFIX OUT [LOG]
#   convert.py ports   CHIP_TOP OUT
import re, sys

PADS = "clk_PAD|rst_n_PAD|input_PAD|output_PAD|bidir_PAD|analog_PAD"

def fixports(s):
    # The chip pads are declared "inout". Yosys needs a direction to compare them.
    def d(m):
        way = "input" if m.group(2) in ("clk_PAD", "rst_n_PAD", "input_PAD") else "output"
        return way + m.group(1) + m.group(2)
    return re.subn(r"\binout\b(\s+(?:wire\s+)?(?:\[[^\]]*\]\s*)?)(" + PADS + r")\b", d, s)

def read(p):
    return open(p, encoding="utf8").read()

if sys.argv[1] == "ports":
    s, n = fixports(read(sys.argv[2]))
    assert n == 6, "expected 6 pad ports, found %d" % n
    open(sys.argv[3], "w", encoding="utf8").write(s)
    sys.exit()

if sys.argv[1] == "facts":
    # convert.py facts GOLD.il ASSERT.il ASSUME.il
    s = read(sys.argv[2])
    a = s.index("\nmodule \\gold\n")
    b = s.index("\nend\n", a) + 1
    mod = s[a:b]
    names = set(re.findall(r"\n  wire (?:[^\\\n]* )?(\\\S+)", mod))
    top = "\\i_chip_core.js_soc.bridge1."
    apb = top + "fifo_master1.master1.master_apb."
    status = [top + "ram.ram[8][%d]" % i for i in range(8, 32)]
    state = [apb + "state[%d]" % i for i in range(3)]
    psel = [apb + "psel[%d]" % i for i in range(1, 4)]
    missing = [x for x in status + state + psel if x not in names]
    assert not missing, "not in the RTL model: " + ", ".join(missing[:4])
    rst = re.search(r"\n  cell \\sg13g2_IOPadIn \\rst_n_pad\n(.*?)\n  end\n", mod, re.S).group(1)
    rst = re.search(r"connect \\p2c (.+)", rst).group(1).strip()
    decl, body = ["  wire \\fact_rst_n"], ["  connect \\fact_rst_n " + rst]
    def op(typ, *x):
        y = "$fact_%d" % len(decl)
        decl.append("  wire " + y)
        body.append("  cell $_%s_ $fact_cell_%d" % (typ, len(decl)))
        body.extend("    connect \\%s %s" % p for p in zip("AB", x))
        body.append("    connect \\Y %s\n  end" % y)
        return y
    def fold(typ, xs):
        r = xs[0]
        for x in xs[1:]:
            r = op(typ, r, x)
        return r
    def atmost1(x):
        return op("NOT", fold("OR", [op("AND", x[i], x[j]) for i in range(len(x)) for j in range(i)]))
    facts = [op("NOT", fold("OR", status)), fold("OR", state), atmost1(state), atmost1(psel)]
    for path, typ in ((sys.argv[3], "$assert"), (sys.argv[4], "$assume")):
        c = ["  cell %s $fact_check_%d\n    connect \\A %s\n    connect \\EN 1'1\n  end" % (typ, i, y)
             for i, y in enumerate(facts)]
        open(path, "w", encoding="utf8").write(s[:b] + "\n".join(decl + body + c) + "\n" + s[b:])
    print("  wrote %d facts" % len(facts))
    sys.exit()

netlist, libfile, PRE, outfile = sys.argv[2:6]

# --- cell functions from the Liberty file
cells = {}
for m in re.finditer(r"\n  cell \((\w+)\) \{(.*?)(?=\n  cell \(|\Z)", read(libfile), re.S):
    body = m.group(2)
    pins = {}
    for p in re.finditer(r"\n    pin \((\w+)\) \{(.*?)\n    \}", body, re.S):
        f = re.search(r'\n      function : "([^"]*)"', p.group(2))
        o = re.search(r'\n      direction : "?(\w+)', p.group(2))
        pins[p.group(1)] = (o.group(1) if o else "", f.group(1) if f else None)
    ff = re.search(r"\n    ff \(IQ,IQN\) \{(.*?)\n    \}", body, re.S)
    if ff:
        ff = dict(re.findall(r'(\w+) : "([^"]*)"', ff.group(1)))
    cells[m.group(1)] = (pins, ff)

def parse(f):
    tok = re.findall(r"\w+|[!*+^()]", f)
    assert "".join(tok) == re.sub(r"\s", "", f), "cannot read function " + f
    pos = [0]
    def peek():
        return tok[pos[0]] if pos[0] < len(tok) else None
    def nxt():
        pos[0] += 1
        return tok[pos[0] - 1]
    def unary():
        t = nxt()
        if t == "!":
            return ("NOT", unary())
        if t == "(":
            e = level(0)
            assert nxt() == ")"
            return e
        return ("PIN", t)
    ops = [("+", "OR"), ("*", "AND"), ("^", "XOR")]
    def level(i):
        if i == 3:
            return unary()
        e = level(i + 1)
        while peek() == ops[i][0]:
            nxt()
            e = (ops[i][1], e, level(i + 1))
        return e
    e = level(0)
    assert peek() is None, "cannot read function " + f
    return e

trees = {}
def tree(f):
    if f not in trees:
        trees[f] = parse(f)
    return trees[f]

# --- netlist
s, n = fixports(read(netlist))
s = re.sub(r"/\*.*?\*/", "", s, flags=re.S)
if n == 0:   # already corrected
    n = len(set(re.findall(r"\b(?:input|output)\b[^;]*?\b(" + PADS + r")\b", s)))
assert n == 6, "expected 6 pad ports, found %d" % n
assert not re.search(r"(?m)^\s*assign\b", s), "unexpected assign statement"

inst = re.compile(r"(?m)^[ \t]*((?:sg13g2_|bondpad)\w*)\s+(\\\S+|\w+)\s*\((.*?)\);[ \t]*$", re.S)
conn = re.compile(r"\.(\w+)\s*\(\s*(\\\S+|[^()\s][^()]*?|)\s*\)")
total = len(re.findall(r"(?m)^[ \t]*(?:sg13g2_|bondpad)\w*\s", s))
found = []
def take(m):
    typ, name, c = m.groups()
    if re.match(r"bondpad|sg13g2_(Filler|Corner)", typ):
        found.append((typ, name, None))
        return ""
    if typ.startswith("sg13g2_IOPad"):
        found.append((typ, name, None))
        return m.group(0)
    c = dict((a, b.strip()) for a, b in conn.findall(c))
    found.append((typ, name, c))
    return ""
s = inst.sub(take, s)
assert len(found) == total, "read %d of %d cells" % (len(found), total)

# --- use the name the RTL model has for the same signal
rename = {}
if len(sys.argv) > 6:
    pairs = {}
    for l in open(sys.argv[6], encoding="utf8"):
        m = re.match(r"Presumably equivalent wires: (\S+)_gold \(\\(\S+)_gold\), ", l)
        if m and not re.search("PAD", m.group(1)):
            pairs[m.group(1)] = m.group(2)
    used = {}
    for a, b in pairs.items():
        used.setdefault(b, []).append(a)
    for a, b in pairs.items():
        if a == b:
            continue
        if len(used[b]) == 1 and b not in pairs:
            rename[a] = b
        else:
            print("  not renamed: %s (RTL name %s)" % (a, b))
    print("  renamed %d signals to their RTL name" % len(rename))

def bare(x):
    return x[1:] if x.startswith("\\") else x
def net(x):
    b = rename.get(bare(x))
    if b is not None:
        return "\\" + b + " "
    return x + " " if x.startswith("\\") else x
if rename:
    s = re.sub(r"\\(\S+)(?=\s)", lambda m: "\\" + rename.get(m.group(1), m.group(1)), s)

# --- who drives what: needed for the reset and clock checks
drv = {}
for typ, name, c in found:
    if c is None:
        continue
    assert typ in cells, "unknown cell " + typ
    for p, (way, f) in cells[typ][0].items():
        if way == "output" and c.get(p):
            assert c[p] not in drv, "two drivers on " + c[p]
            drv[c[p]] = (typ, c)

clkpad = re.search(r"sg13g2_IOPadIn\s+clk_pad\s*\((.*?)\);", s, re.S).group(1)
clkroot = dict(conn.findall(clkpad))["p2c"].strip()
def clock_ok(x):
    inv = 0
    for _ in range(100):
        if x == clkroot:
            return inv % 2 == 0
        if x not in drv:
            return False
        typ, c = drv[x]
        f = [f for way, f in cells[typ][0].values() if way == "output"][0]
        if f == "A":
            pass
        elif f in ("!(A)", "!A"):
            inv += 1
        else:
            return False
        x = c["A"]
    return False

# --- write the cells as primitive gates
out = []
cnt = [0]
def gate(typ, y, *a):
    cnt[0] += 1
    ports = "".join(".%s(%s), " % (p, x) for p, x in zip("AB", a))
    out.append("\\$_%s_ %sg%d (%s.Y(%s));" % (typ, PRE, cnt[0], ports, y))
wires = []
def tmp():
    wires.append("%st%d" % (PRE, len(wires)))
    return wires[-1]
def leaf(e, c, typ):
    if e[1] in ("0", "1"):
        return "1'b" + e[1]
    assert c.get(e[1]), "pin %s of %s is open" % (e[1], typ)
    return net(c[e[1]])
def emit(e, c, y, typ):
    if e[0] == "PIN":
        gate("BUF", y, leaf(e, c, typ))
        return
    a = []
    for x in e[1:]:
        if x[0] == "PIN":
            a.append(leaf(x, c, typ))
        else:
            a.append(tmp())
            emit(x, c, a[-1], typ)
    gate(e[0], y, *a)

nff = badclk = badrst = 0
for typ, name, c in found:
    if c is None:
        continue
    pins, ff = cells[typ]
    if ff:
        assert ff.get("clocked_on") == "CLK" and ff.get("next_state") == "D" and ff.get("clear") == "!RESET_B", typ
        nff += 1
        badclk += not clock_ok(c["CLK"])
        r = drv.get(c["RESET_B"])
        badrst += not (r and r[0] == "sg13g2_tiehi")
        assert c.get("Q") and not c.get("Q_N"), "unexpected flip-flop outputs on " + name
        out.append("\\$_DFF_P_ %sff%d (.D(%s), .C(%s), .Q(%s));" % (PRE, nff, net(c["D"]), net(c["CLK"]), net(c["Q"])))
        continue
    for p, (way, f) in pins.items():
        if way == "output" and c.get(p):
            assert f is not None, "no function for " + typ
            emit(tree(f), c, net(c[p]), typ)
print("  %s: %d cells, %d flip-flops, %d gates" % (PRE.rstrip("_"), len(found), nff, cnt[0]))
assert badrst == 0, "%d flip-flop resets are not tied high" % badrst
assert badclk == 0, "%d flip-flop clocks do not trace to the clock pad" % badclk
print("  all flip-flop clocks trace to the clock pad with the right polarity")
i = s.rindex("endmodule")
decl = "".join("wire %s;\n" % w for w in wires)
# declarations must come before use
j = s.index(";", s.index("module chip_top")) + 1
open(outfile, "w", encoding="utf8").write(s[:j] + "\n" + decl + s[j:i] + "\n".join(out) + "\nendmodule\n")
PYEOF

yos() {  # script name without .ys
  docker run --rm --memory="${JS_MEM:-5g}" --memory-swap="${JS_SWAP:-16g}" --cpus=2 --user "$(id -u):$(id -g)" \
    -e HOME=/tmp -v "$HOME:$HOME" ${JS_MOUNT:+-v "$JS_MOUNT:$JS_MOUNT"} -w "$W" ghcr.io/librelane/librelane:3.0.11 \
    yosys -L "$1.log" "$1.ys" > /dev/null
  local rc=$?
  [ "$rc" = 0 ] && return 0
  echo "YOSYS STOPPED (step $1, exit code $rc). 137 means it was killed, usually for lack of memory. Last lines:"
  tail -n 8 "$1.log"
  return 1
}

netlist() {  # file, name
cat <<EOF
read_verilog -lib $IO
read_verilog -icells $1
hierarchy -check -top chip_top
rename chip_top $2
design -stash $2
EOF
}

join() {
cat <<EOF
read_verilog -lib $IO
design -copy-from gold -as gold gold
design -copy-from gate -as gate gate
equiv_make gold gate equiv
hierarchy -top equiv
EOF
}

echo "Preparing netlists ($MODE)"
if [ "$MODE" = rtl ]; then
  python3 convert.py ports "$T/src/chip_top.sv" chip_top.sv || exit 1
  python3 convert.py netlist "$SYN" "$LIB" syn_ first_eq.v || exit 1
  {
    cat <<EOF
read_verilog -lib $IO
read_verilog -sv -DPAD_sg13g2_io chip_top.sv $T/src/chip_core.sv $(ls "$T"/src/js_soc/*.sv | tr '\n' ' ')
hierarchy -check -top chip_top
proc
flatten
opt -nodffe -nosdff
fsm
opt
memory -nomap
opt_clean
memory_map
opt
async2sync
techmap
opt_clean
splitnets
rename chip_top gold
write_rtlil gold.il
design -stash gold
EOF
    netlist first_eq.v gate
    join
  } > names.ys
  echo "Step 1 of 3: reading the RTL and pairing names"
  yos names || exit 1
  python3 convert.py netlist "$SYN" "$LIB" syn_ gate_eq.v names.log || exit 1
  python3 convert.py facts gold.il gold_assert.il gold_assume.il || exit 1
  cat > facts.ys <<EOF
read_rtlil gold_assert.il
setattr -unset init gold/w:*
sat -seq 2 -prove-skip 1 -set-at 1 fact_rst_n 1'0 -prove-asserts -verify -ignore_unknown_cells gold
sat -tempinduct -tempinduct-inductonly -seq 1 -maxsteps 1 -prove-asserts -verify -ignore_unknown_cells gold
EOF
  echo "Step 2 of 3: proving the facts about the RTL after reset"
  yos facts || exit 1
  if ! grep -q "Import proof for assert" facts.log || ! grep -q "no model found: SUCCESS" facts.log \
     || ! grep -q "Induction step proven: SUCCESS" facts.log; then
    echo "The facts were not proven. Last lines:"; tail -n 8 facts.log; exit 1
  fi
  echo "  proven: true after one reset cycle, and stay true"
  echo "Step 3 of 3: the equivalence proof"
  { echo "read_rtlil gold_assume.il"; echo "design -stash gold"; netlist gate_eq.v gate; } > equiv.ys
else
  python3 convert.py netlist "$SYN" "$LIB" syn_ gold_eq.v || exit 1
  python3 convert.py netlist "$PNR" "$LIB" pnr_ gate_eq.v || exit 1
  { netlist gold_eq.v gold; netlist gate_eq.v gate; } > equiv.ys
fi
# equiv_induct first tries to prove all points as one problem. For "rtl" that never
# finished, so equiv_simple is used there: the same induction, one point at a time.
# The second call only sees the points that the first one could not prove.
PROVE="equiv_induct"
[ "$MODE" = rtl ] && PROVE="equiv_simple -seq 1 -set-assumes
equiv_simple -seq 2 -set-assumes"
{ join; echo "$PROVE"; echo "equiv_status"; } >> equiv.ys

echo "Proving equivalence ($MODE). This can take a long time. Full log: $W/equiv.log"
S=$SECONDS
( while sleep 300 > /dev/null 2>&1; do
    echo "  $(( (SECONDS - S) / 60 )) min: $(grep -c ' success!$' equiv.log) proven, $(grep -c ' failed\.$' equiv.log) failed attempts"
  done ) &
MON=$!
trap 'kill $MON 2>/dev/null' EXIT
yos equiv
RC=$?
kill $MON 2>/dev/null
wait $MON 2>/dev/null
echo "Time: $(( (SECONDS - S) / 60 )) min"
echo "Inputs joined: RTL/reference side $(grep -c '^Changing input .*_gold (' equiv.log), netlist side $(grep -c '^Changing input .*_gate (' equiv.log)"
echo "Pairs with different names: $(grep '^Presumably equivalent wires' equiv.log | grep -v PAD | sed -E 's/^Presumably equivalent wires: ([^ ]+) \(\\?([^ ]+)\), .*/\1 \2/' | awk '$1 != $2' | wc -l)"
grep -E "Found .*equiv cells|Of those cells|Equivalence successfully" equiv.log | tail -n 3
if grep -q "Unproven .equiv" equiv.log; then
  echo "Unproven points by signal:"
  grep "Unproven .equiv" equiv.log | sed -E 's/.*: \\?//; s/ .*//; s/_gold$//; s/\[[0-9]+\]/[]/g' | sort | uniq -c | sort -rn | head -n 60
fi
if [ "$RC" = 0 ] && grep -q "Equivalence successfully proven" equiv.log; then echo "EQUIVALENCE ($MODE) PASSED"
else echo "EQUIVALENCE ($MODE) NOT PROVEN"; exit 1; fi
