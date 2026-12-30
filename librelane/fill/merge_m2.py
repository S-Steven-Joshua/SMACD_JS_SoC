import json, pya
W = pya.Box(400000, 400000, 1200000, 1200000)
KEEP = W.enlarged(420, 420)
ly = pya.Layout(True); ly.read(filled)
p = pya.Layout(True); p.read(patch)
assert abs(ly.dbu - 0.001) < 1e-9 and abs(p.dbu - 0.001) < 1e-9, "unexpected grid"
top = ly.cell("chip_top")
li = ly.layer(10, 22)
ids = {c.cell_index() for c in ly.each_cell() if c.name.startswith("Met2_")}
assert ids, "old Metal2 fill not found"
old = [i for i in top.each_inst() if i.cell_index in ids and i.bbox().overlaps(KEEP)]
back = []
for i in old:
    a = i.cell_inst
    assert a.trans.rot == 0, "rotated fill"
    box = ly.cell(i.cell_index).bbox()
    for r in range(max(1, a.na)):
        for c in range(max(1, a.nb)):
            x = a.trans.disp.x + a.a.x * r + a.b.x * c
            y = a.trans.disp.y + a.a.y * r + a.b.y * c
            if not box.moved(x, y).overlaps(KEEP):
                back.append((i.cell_index, x, y))
for i in old:
    i.delete()
for ci, x, y in back:
    top.insert(pya.CellInstArray(ci, pya.Trans(x, y)))
assert pya.Region(top.begin_shapes_rec_overlapping(li, KEEP)).is_empty(), "old fill left in centre"
new = pya.Region(p.top_cell().begin_shapes_rec(p.layer(10, 22)))
assert new.count() > 10000, "new fill missing"
cell = ly.create_cell("M2_CENTRE_FILL")
cell.shapes(li).insert(new)
top.insert(pya.CellInstArray(cell.cell_index(), pya.Trans()))
near = KEEP.enlarged(1000, 1000)
f = pya.Region(top.begin_shapes_rec_overlapping(li, near))
m = pya.Region(top.begin_shapes_rec_overlapping(ly.layer(10, 0), near))
bad = f.space_check(420).count() + f.separation_check(m, 420).count() + (f & m).count()
pct = 100.0 * ((f + m) & pya.Region(W)).merged().area() / W.area()
print("New pieces:", new.count())
print("Spacing errors:", bad)
print("Metal2 centre: %.2f %%" % pct)
assert bad == 0 and pct > 25.0, "check failed, GDS not written"
ly.write(out)
st = json.load(open(state_in))
assert isinstance(st["gds"], str), "unexpected state file"
st["gds"] = out
json.dump(st, open(state_out, "w"), indent=2)
print("PATCH OK")
