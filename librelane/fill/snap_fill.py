import json, re, pya
ly = pya.Layout(True); ly.read(src)
assert abs(ly.dbu - 0.001) < 1e-9, "unexpected grid"
top = ly.cell("chip_top")
GDS = {1: 8, 2: 10, 3: 30, 4: 50, 5: 67}
def fill(g): return pya.Region(top.begin_shapes_rec(ly.layer(g, 22)))
def off(): return {g: fill(g).grid_check(5, 5).count() for g in GDS.values()}
def spacing(g):
    f = fill(g); m = pya.Region(top.begin_shapes_rec(ly.layer(g, 0)))
    s = f.space_check(420); t = f.separation_check(m, 420); o = f & m
    return f, (s.count(), t.count(), o.count()), s.polygons(1) + t.polygons(1) + o
def show(text):
    for g in (10, 30):
        print(text, "layer", g, "(fill-fill, fill-wire, overlap):", spacing(g)[1])
ids = {}
for c in ly.each_cell():
    k = re.match(r"Met([1-5])_", c.name)
    if k: ids[c.cell_index()] = GDS[int(k.group(1))]
assert ids, "fill cells not found"
centre = ly.cell("M2_CENTRE_FILL").shapes(ly.layer(10, 22))

print("Off-grid before:", off())
show("Spacing before,")

# 1. move fill onto the 5 nm grid
old, new = [], []
for i in top.each_inst():
    if i.cell_index not in ids: continue
    a = i.cell_inst.dup()
    assert a.trans.rot == 0, "rotated fill"
    assert not any(v % 5 for v in (a.a.x, a.a.y, a.b.x, a.b.y)), "off-grid step"
    x, y = a.trans.disp.x, a.trans.disp.y
    if x % 5 or y % 5:
        a.trans = pya.Trans(x // 5 * 5, y // 5 * 5)
        old.append(i); new.append(a)
for i in old: i.delete()
for a in new: top.insert(a)
boxes = []
for p in pya.Region(centre).each():
    assert p.is_box(), "unexpected shape"
    b = p.bbox()
    boxes.append(b.moved(-(b.left % 5), -(b.bottom % 5)))
show("Spacing after move,")

# 2. remove only the squares that break spacing
key = lambda b: (b.left, b.bottom, b.right, b.top)
drop = {g: set() for g in GDS.values()}
for g in (10, 30):
    f, n, v = spacing(g)
    if sum(n): drop[g] = {key(p.bbox()) for p in f.interacting(v).each()}
total = sum(len(d) for d in drop.values())
print("Squares to remove:", total)
assert total <= 1000, "too many squares to remove, GDS not written"
old, keep, removed = [], [], 0
for i in top.each_inst():
    d = drop.get(ids.get(i.cell_index))
    if not d: continue
    a = i.cell_inst
    box = ly.cell(i.cell_index).bbox()
    good, hit = [], 0
    for r in range(max(1, a.na)):
        for c in range(max(1, a.nb)):
            x = a.trans.disp.x + a.a.x * r + a.b.x * c
            y = a.trans.disp.y + a.a.y * r + a.b.y * c
            if key(box.moved(x, y)) in d: hit += 1
            else: good.append((i.cell_index, x, y))
    if hit:
        removed += hit; old.append(i); keep += good
for i in old: i.delete()
for ci, x, y in keep: top.insert(pya.CellInstArray(ci, pya.Trans(x, y)))
centre.clear()
for b in boxes:
    if key(b) in drop[10]: removed += 1
    else: centre.insert(b)
print("Squares removed:", removed)

# 3. check again
after = off()
print("Off-grid after: ", after)
show("Spacing final,")
bad = sum(sum(spacing(g)[1]) for g in (10, 30))
assert bad == 0 and not any(after.values()), "check failed, GDS not written"
ly.write(out)
st = json.load(open(state_in)); st["gds"] = out
json.dump(st, open(state_out, "w"), indent=2)
print("SNAP OK")
