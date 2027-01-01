"""Sends a piece through a real Blender and back, and checks that nothing is lost.

Run with Blender's Python module:
    python round_trip.py PATH_TO_ArtExchange
"""

import importlib.util
import json
import os
import subprocess
import sys
import tempfile

import bpy
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = sys.argv[-1]
HEAD, HORN, HAT = (f"00000000-0000-4000-8000-00000000000{n}" for n in (1, 2, 3))

spec = importlib.util.spec_from_file_location("art3d_link", os.path.join(HERE, "..", "art3d_link.py"))
link = importlib.util.module_from_spec(spec)
sys.modules["art3d_link"] = link
spec.loader.exec_module(link)

folder = tempfile.mkdtemp()
passed = []


def path(name):
    return os.path.join(folder, name)


def phone(*arguments):
    out = subprocess.run([TOOL, *arguments], capture_output=True, text=True)
    assert out.returncode == 0, out.stderr
    return json.loads(out.stdout) if out.stdout.strip() else None


def start():
    """A clean Blender with the sample piece opened."""
    bpy.ops.wm.read_factory_settings(use_empty=True)
    link.register()
    assert bpy.ops.art3d.open(filepath=SAMPLE) == {"FINISHED"}


def objects():
    return {o[link.ID]: o for o in bpy.data.objects if link.ID in o}


def send(name="back.art3d"):
    assert bpy.ops.art3d.send(filepath=path(name)) == {"FINISHED"}
    return phone("merge", path(name))


def by_id(report):
    return {o["id"]: o for o in report["objects"]}


def rewrite(name, change):
    """The sample as the phone might send it later, after more work there."""
    index, meshes = link.read_piece(SAMPLE)
    arrays = {key: {k: v.copy() for k, v in value[0].items()} for key, value in meshes.items()}
    change(index, arrays)
    import zipfile
    with zipfile.ZipFile(path(name), "w", zipfile.ZIP_STORED) as archive:
        for entry in index["objects"]:
            data = link.encode_mesh(arrays[entry["id"]])
            archive.writestr(entry["mesh"], data)
            entry["sent"] = {
                "mesh": link.zlib.crc32(data), **{k: entry[k] for k in ("position", "rotation", "scale")}}
        archive.writestr("exchange.json", json.dumps(index))
    return path(name)


def test(body):
    start()
    body()
    link.unregister()
    passed.append(body.__name__)
    print("passed", body.__name__)


SAMPLE = path("sample.art3d")
phone("make", SAMPLE)
ORIGINAL = by_id(phone("merge", SAMPLE))


def untouched_comes_back_exactly():
    report = send()
    assert report["samePiece"] and report["changed"] == report["conflicts"] == report["added"] == 0, report
    assert by_id(report) == ORIGINAL


def it_stands_the_right_way_up():
    head, hat = objects()[HEAD], objects()[HAT]
    assert hat.location.z > 1.3 and abs(hat.location.y - 0.2) < 1e-5
    # Faces point outward: the volume is positive.
    import bmesh
    b = bmesh.new()
    b.from_mesh(head.data)
    assert b.calc_volume(signed=True) > 3
    b.free()


def an_edit_reaches_the_phone():
    head = objects()[HEAD]
    top = max(head.data.vertices, key=lambda v: v.co.z)
    top.co.z += 0.5
    report = send()
    assert report["changed"] == 1 and report["conflicts"] == 0
    now = by_id(report)
    assert abs(now[HEAD]["top"] - ORIGINAL[HEAD]["top"] - 0.5) < 1e-5
    assert now[HORN] == ORIGINAL[HORN] and now[HAT] == ORIGINAL[HAT]


def a_move_reaches_the_phone():
    objects()[HAT].location.z += 2
    now = by_id(send())
    assert np.allclose(now[HAT]["position"], [0, 3.4, -0.2], atol=1e-5)
    assert now[HAT]["fingerprint"] == ORIGINAL[HAT]["fingerprint"]


def modifiers_and_weights_survive_an_update():
    head = objects()[HEAD]
    head.modifiers.new("Bend", "SIMPLE_DEFORM").angle = 0.7
    group = head.vertex_groups.new(name="Jaw")
    group.add(range(0, 300), 0.75, "REPLACE")
    head.shape_key_add(name="Basis")
    smile = head.shape_key_add(name="Smile")
    smile.data[5].co.x += 0.3
    before = {v.index for v in head.data.vertices if v.groups}

    def change(index, arrays):
        arrays[HEAD]["position"][:, 1] += 0.1

    bpy.ops.art3d.open(filepath=rewrite("later.art3d", change))
    assert objects()[HEAD] == head and len(objects()) == 3
    assert head.modifiers["Bend"].angle == np.float32(0.7)
    assert {v.index for v in head.data.vertices if v.groups} == before
    assert abs(head.data.vertices[0].groups[0].weight - 0.75) < 1e-6
    keys = head.data.shape_keys.key_blocks
    assert abs(keys["Smile"].data[5].co.x - keys["Basis"].data[5].co.x - 0.3) < 1e-5


def weights_follow_when_the_phone_adds_detail():
    head = objects()[HEAD]
    head.modifiers.new("Bend", "SIMPLE_DEFORM")
    group = head.vertex_groups.new(name="Top")
    group.add([v.index for v in head.data.vertices if v.co.z > 0], 1, "REPLACE")

    def change(index, arrays):
        # Other faces altogether: the horn's mesh, blown up to the head's size.
        arrays[HEAD] = {k: v.copy() for k, v in arrays[HORN].items()}

    bpy.ops.art3d.open(filepath=rewrite("later.art3d", change))
    assert len(head.data.vertices) == ORIGINAL[HORN]["points"] and "Bend" in head.modifiers
    weighted = [v for v in head.data.vertices if v.groups and v.groups[0].weight > 0.5]
    assert weighted and all(v.co.z > -0.15 for v in weighted)


def work_on_both_sides_keeps_both():
    head = objects()[HEAD]
    head.data.vertices[10].co.x += 0.2
    mine = head.data.vertices[10].co.copy()

    def change(index, arrays):
        arrays[HEAD]["position"][20, 0] += 0.4

    bpy.ops.art3d.open(filepath=rewrite("later.art3d", change))
    aside = bpy.data.objects["Head (Blender version)"]
    assert (aside.data.vertices[10].co - mine).length < 1e-6 and link.ID not in aside
    assert (head.data.vertices[10].co - mine).length > 0.1


def the_twin_is_there_and_is_not_sent_twice():
    horn = objects()[HORN]
    assert link.MIRROR in horn.modifiers and link.MIRROR not in objects()[HEAD].modifiers
    shape = horn.evaluated_get(bpy.context.evaluated_depsgraph_get()).to_mesh()
    assert len(shape.vertices) == 2 * ORIGINAL[HORN]["points"]
    xs = [(horn.matrix_world @ v.co).x for v in shape.vertices]
    assert abs(min(xs) + max(xs)) < 1e-4
    report = by_id(send())
    assert report[HORN] == ORIGINAL[HORN]


def new_copied_and_deleted_shapes_follow():
    bpy.data.objects.remove(objects()[HAT])
    piece = link.piece_collection("00000000-0000-4000-8000-000000000009")
    horn = objects()[HORN]
    copy = horn.copy()
    copy.data = horn.data.copy()
    copy.location.y += 1
    piece.objects.link(copy)
    cube = bpy.data.meshes.new("Box")
    cube.from_pydata(
        [(x, y, z) for x in (0, 1) for y in (0, 1) for z in (0, 1)], [],
        [(0, 1, 3, 2), (4, 6, 7, 5), (0, 4, 5, 1), (2, 3, 7, 6), (0, 2, 6, 4), (1, 5, 7, 3)])
    piece.objects.link(bpy.data.objects.new("Box", cube))
    report = send()
    assert report["added"] == 2 and report["removed"] == 1 and report["conflicts"] == 0, report
    assert len(report["objects"]) == 4


def hiding_something_does_not_delete_it():
    objects()[HAT].hide_set(True)
    report = send()
    assert report["removed"] == 0 and report["changed"] == 0 and len(report["objects"]) == 3, report


def changes_survive_saving_the_blend_file():
    objects()[HEAD].data.vertices[3].co.x += 0.25
    bpy.ops.wm.save_as_mainfile(filepath=path("work.blend"))
    bpy.ops.wm.open_mainfile(filepath=path("work.blend"))
    report = send()
    assert report["changed"] == 1 and report["conflicts"] == 0


def strange_files_are_refused_kindly():
    with open(path("bad.art3d"), "wb") as f:
        f.write(b"nothing useful")
    try:
        result = bpy.ops.art3d.open(filepath=path("bad.art3d"))
        assert result == {"CANCELLED"}
    except RuntimeError as problem:
        assert "Traceback" not in str(problem)
    assert len(objects()) == 3


for body in (
    untouched_comes_back_exactly, it_stands_the_right_way_up, an_edit_reaches_the_phone,
    a_move_reaches_the_phone, modifiers_and_weights_survive_an_update,
    weights_follow_when_the_phone_adds_detail, work_on_both_sides_keeps_both,
    the_twin_is_there_and_is_not_sent_twice, new_copied_and_deleted_shapes_follow,
    hiding_something_does_not_delete_it, changes_survive_saving_the_blend_file, strange_files_are_refused_kindly,
):
    test(body)
print(f"{len(passed)} round trips passed in Blender {bpy.app.version_string}")
