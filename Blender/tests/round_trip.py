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
    before = {e["id"]: json.loads(json.dumps(e)) for e in index["objects"]}
    change(index, arrays)
    for entry in index["objects"]:
        old = before.get(entry["id"])
        if old is None:
            continue
        if link.zlib.crc32(link.encode_mesh(arrays[entry["id"]])) != meshes[entry["id"]][1]:
            link.advance(entry["meshVersion"])
        if not link.same_place(entry, old):
            link.advance(entry["placeVersion"])
    import zipfile
    with zipfile.ZipFile(path(name), "w", zipfile.ZIP_STORED) as archive:
        for entry in index["objects"]:
            archive.writestr(entry["mesh"], link.encode_mesh(arrays[entry["id"]]))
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


# More than one trip, with the phone's side kept in a folder in between.

def trip():
    """A phone of its own, and a fresh Blender that has opened what it sent."""
    bpy.ops.wm.read_factory_settings(use_empty=True)
    here = tempfile.mkdtemp()
    calls = iter(range(99))

    def act(*arguments):
        return phone(here, *arguments)

    def to_blender():
        act("make", path("out.art3d"))
        assert bpy.ops.art3d.open(filepath=path("out.art3d")) == {"FINISHED"}

    def to_phone():
        name = path(f"in{next(calls)}.art3d")
        assert bpy.ops.art3d.send(filepath=name) == {"FINISHED"}
        return act("merge", name)

    to_blender()
    return act, to_blender, to_phone


def hidden():
    return sorted(o.name for o in bpy.data.objects if o.type == "MESH" and o.hide_get())


def only_blender_changes_again_and_again():
    act, to_blender, to_phone = trip()
    for n in range(3):
        objects()[HEAD].data.vertices[n].co.z += 0.4
        report = to_phone()
        assert report["changed"] == 1 and report["conflicts"] == 0, report
    to_blender()
    assert hidden() == [], hidden()
    report = to_phone()
    assert report["changed"] == report["conflicts"] == 0


def a_shape_made_in_blender_goes_back_and_forth():
    act, to_blender, to_phone = trip()
    bpy.ops.mesh.primitive_cube_add(size=0.4, location=(0, 0, 2))
    hat = bpy.context.object
    assert to_phone()["added"] == 1
    act("push", hat[link.ID])
    objects()[HEAD].data.vertices[3].co.x += 0.2
    report = to_phone()
    assert report["added"] == 0 and report["changed"] == 1 and report["conflicts"] == 0, report
    # Blender goes on working on it, and so does the phone.
    hat.data.vertices[0].co.x -= 0.1
    to_blender()
    assert hidden() == [f"{hat.name} (Blender version)"] or len(hidden()) == 1, hidden()


def both_moved_it():
    act, to_blender, to_phone = trip()
    objects()[HAT].location.x += 1
    act("move", HAT)
    to_blender()
    assert hidden() == ["Hat (Blender version)"]


def deleted_in_blender_stays_deleted():
    act, to_blender, to_phone = trip()
    bpy.data.objects.remove(objects()[HAT])
    to_blender()
    assert HAT not in objects()
    report = to_phone()
    assert report["removed"] == 1 and len(report["objects"]) == 2


def deleted_on_the_phone_stays_deleted():
    act, to_blender, to_phone = trip()
    bpy.ops.mesh.primitive_cube_add(size=0.4)
    made = bpy.context.object
    to_phone()
    act("drop", made[link.ID])
    report = to_phone()
    assert report["added"] == report["conflicts"] == 0 and len(report["objects"]) == 3, report
    to_blender()
    assert made.hide_get() and hidden() == [made.name]
    # Shown again, it goes back to the phone.
    made.hide_set(False)
    assert to_phone()["added"] == 1
    to_blender()
    assert hidden() == []


def files_that_cross_lose_nothing():
    act, to_blender, to_phone = trip()
    act("push", HEAD)
    act("make", path("crossed.art3d"))
    objects()[HEAD].data.vertices[5].co.z += 0.4
    report = to_phone()
    assert report["conflicts"] == 1, report
    bpy.ops.art3d.open(filepath=path("crossed.art3d"))
    assert hidden() == ["Head (Blender version)"]


def a_move_survives_news_about_something_else():
    act, to_blender, to_phone = trip()
    objects()[HAT].location.x += 3
    bpy.ops.art3d.send(filepath=path("never_opened.art3d"))
    act("push", HEAD)
    to_blender()
    report = by_id(to_phone())
    assert abs(report[HAT]["position"][0] - 3) < 1e-4, report[HAT]


def a_failed_save_forgets_nothing():
    act, to_blender, to_phone = trip()
    objects()[HAT].location.x += 3
    try:
        bpy.ops.art3d.send(filepath=path("no such folder/x.art3d"))
    except RuntimeError:
        pass
    assert abs(by_id(to_phone())[HAT]["position"][0] - 3) < 1e-4


def going_back_to_an_earlier_shape_goes_across():
    act, to_blender, to_phone = trip()
    point = objects()[HEAD].data.vertices[5]
    was = point.co.copy()
    start = by_id(act("merge", SAMPLE))[HEAD]["fingerprint"]
    point.co.z += 0.4
    assert by_id(to_phone())[HEAD]["fingerprint"] != start
    objects()[HEAD].data.vertices[5].co = was
    bpy.ops.art3d.send(filepath=path("never_opened.art3d"))
    report = to_phone()
    assert by_id(report)[HEAD]["fingerprint"] == start, (report["changed"], report["conflicts"], start, by_id(report)[HEAD])
    to_blender()
    assert hidden() == [] and (objects()[HEAD].data.vertices[5].co - was).length == 0


def closing_without_saving_cannot_replace_what_was_sent():
    act, to_blender, to_phone = trip()
    blend = path("unsaved.blend")
    bpy.ops.wm.save_as_mainfile(filepath=blend)
    objects()[HEAD].data.vertices[5].co.z += 0.4
    bpy.ops.mesh.primitive_cube_add(size=0.4)
    assert to_phone()["added"] == 1
    bpy.ops.wm.open_mainfile(filepath=blend)
    for n in (7, 8):
        objects()[HEAD].data.vertices[n].co.z += 0.4
        bpy.ops.art3d.send(filepath=path("never_opened.art3d"))
    bpy.ops.mesh.primitive_cube_add(size=0.4)
    report = to_phone()
    assert report["conflicts"] == 1 and report["added"] == 0, report


def work_on_something_deleted_here_brings_it_back():
    act, to_blender, to_phone = trip()
    bpy.data.objects.remove(objects()[HAT])
    act("push", HAT)
    to_blender()
    assert HAT in objects()
    report = to_phone()
    assert report["removed"] == report["conflicts"] == 0


def linked_copies_take_their_own_shapes():
    act, to_blender, to_phone = trip()
    head = objects()[HEAD]
    twin = head.copy()
    bpy.context.view_layer.update()
    link.active_piece(bpy.context).objects.link(twin)
    assert twin.data is head.data or twin.data == head.data
    assert to_phone()["added"] == 1
    act("push", HEAD)
    to_blender()
    assert head.data != twin.data
    assert max((a.co - b.co).length for a, b in zip(head.data.vertices, twin.data.vertices)) > 0.2
    assert to_phone()["changed"] == 0


def parented_shapes_stay_where_the_phone_says():
    for child, parent in ((HEAD, HAT), (HAT, HEAD)):
        act, to_blender, to_phone = trip()
        a, b = objects()[child], objects()[parent]
        a.parent = b
        a.matrix_parent_inverse = b.matrix_world.inverted()
        bpy.context.view_layer.update()
        act("move", child)
        act("move", parent)
        to_blender()
        assert hidden() == [], hidden()
        report = to_phone()
        assert report["changed"] == report["conflicts"] == 0, report


def undo_in_blender_cannot_claim_what_it_took_back():
    act, to_blender, to_phone = trip()
    before = objects()[HEAD].data.vertices[0].co.copy()
    first = act("merge", SAMPLE)
    piece = link.active_piece(bpy.context)
    was = piece[link.KNOWN]
    act("push", HEAD)
    to_blender()
    bpy.ops.art3d.send(filepath=path("never_opened.art3d"))
    # What undo does, which needs a window to run for real.
    piece[link.KNOWN] = was
    objects()[HEAD].data.vertices[0].co = before
    objects()[HAT].location.x += 1
    report = to_phone()
    assert report["changed"] == 1 and by_id(report)[HEAD]["fingerprint"] != by_id(first)[HEAD]["fingerprint"]


def a_deletion_taken_back_goes_across_too():
    act, to_blender, to_phone = trip()
    piece = link.active_piece(bpy.context)
    was, hat = piece[link.KNOWN], objects()[HAT]
    piece.objects.unlink(hat)
    assert to_phone()["removed"] == 1
    piece[link.KNOWN] = was
    piece.objects.link(hat)
    assert to_phone()["added"] == 1


def far_from_the_middle():
    act, to_blender, to_phone = trip()
    objects()[HAT].location.x = 1000.1
    to_phone()
    to_blender()
    objects()[HAT].location.x += 1
    act("push", HEAD)
    to_blender()
    assert hidden() == [] and objects()[HAT].location.x > 1001


def a_piece_switched_off_in_this_view():
    act, to_blender, to_phone = trip()
    piece = link.active_piece(bpy.context)
    objects()[HEAD].data.vertices[5].co.z += 0.4
    act("push", HEAD)
    link.find_layer(bpy.context.view_layer.layer_collection, piece).exclude = True
    to_blender()
    assert bpy.data.objects["Head (Blender version)"].hide_viewport


def what_is_added_the_usual_way_goes_along():
    bpy.ops.wm.read_factory_settings()  # With the cube, light and camera everyone starts with.
    assert bpy.ops.art3d.open(filepath=SAMPLE) == {"FINISHED"}
    bpy.ops.mesh.primitive_uv_sphere_add(radius=0.2)
    report = send()
    assert report["added"] == 1, report
    # Put somewhere else, but selected when saving.
    loose = bpy.data.objects.new("Loose", bpy.context.object.data.copy())
    bpy.context.scene.collection.objects.link(loose)
    loose.select_set(True)
    assert send()["added"] == 2


def a_copy_never_stands_in_for_its_original():
    horn = objects()[HORN]
    copy = horn.copy()
    copy.data = horn.data.copy()
    link.piece_collection("00000000-0000-4000-8000-000000000009").objects.link(copy)

    def change(index, arrays):
        arrays[HORN]["position"][:, 1] += 0.1

    before = copy.data.vertices[0].co.copy()
    bpy.ops.art3d.open(filepath=rewrite("later.art3d", change))
    assert (copy.data.vertices[0].co - before).length == 0 and (horn.data.vertices[0].co - before).length > 0.05


def a_shape_from_another_piece_is_new():
    horn = objects()[HORN]
    other = bpy.data.collections.new("Other")
    other[link.PIECE], other[link.TITLE] = "00000000-0000-4000-8000-00000000000A", "Other"
    bpy.context.scene.collection.children.link(other)
    copy = horn.copy()
    copy.data = horn.data.copy()
    other.objects.link(copy)
    bpy.context.view_layer.objects.active = copy
    link.send_piece(bpy.context, other, path("other.art3d"))
    index, _ = link.read_piece(path("other.art3d"))
    assert len(index["objects"]) == 1 and index["objects"][0]["id"] != HORN and not index["objects"][0]["meshVersion"]["seen"]


def new_faces_keep_the_old_shape_keys_aside():
    head = objects()[HEAD]
    head.shape_key_add(name="Basis")
    head.shape_key_add(name="Smile")

    def change(index, arrays):
        arrays[HEAD] = {k: v.copy() for k, v in arrays[HORN].items()}

    bpy.ops.art3d.open(filepath=rewrite("later.art3d", change))
    assert head.data.shape_keys is None and len(head.data.vertices) == ORIGINAL[HORN]["points"]
    aside = bpy.data.objects["Head (before new faces)"]
    assert "Smile" in aside.data.shape_keys.key_blocks and aside.hide_get()

    def again(index, arrays):
        change(index, arrays)
        arrays[HEAD]["position"][:, 1] += 0.1

    assert bpy.ops.art3d.open(filepath=rewrite("later.art3d", again)) == {"FINISHED"}


def applying_the_mirror_leaves_one_shape():
    horn = objects()[HORN]
    bpy.context.view_layer.objects.active = horn
    bpy.ops.object.modifier_apply(modifier=link.MIRROR)
    report = by_id(send())
    assert report[HORN]["mirrors"] is False and report[HORN]["points"] == 2 * ORIGINAL[HORN]["points"]


def broken_meshes_are_refused():
    index, meshes = link.read_piece(SAMPLE)
    good = meshes[HEAD][0]
    for key, at, value in (("faceOffset", 1, 9_000_000), ("corner", 0, 9_000_000), ("position", 0, 1e20)):
        bad = {k: v.copy() for k, v in good.items()}
        bad[key][at] = value
        try:
            link.decode_mesh(link.encode_mesh(bad))
            assert False, key
        except ValueError:
            pass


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
    only_blender_changes_again_and_again, a_shape_made_in_blender_goes_back_and_forth, both_moved_it,
    files_that_cross_lose_nothing, a_move_survives_news_about_something_else, a_failed_save_forgets_nothing,
    going_back_to_an_earlier_shape_goes_across, closing_without_saving_cannot_replace_what_was_sent,
    work_on_something_deleted_here_brings_it_back, linked_copies_take_their_own_shapes, parented_shapes_stay_where_the_phone_says,
    undo_in_blender_cannot_claim_what_it_took_back, a_deletion_taken_back_goes_across_too, far_from_the_middle, a_piece_switched_off_in_this_view,
    deleted_in_blender_stays_deleted, deleted_on_the_phone_stays_deleted, what_is_added_the_usual_way_goes_along,
    a_copy_never_stands_in_for_its_original, a_shape_from_another_piece_is_new,
    new_faces_keep_the_old_shape_keys_aside, applying_the_mirror_leaves_one_shape, broken_meshes_are_refused,
):
    test(body)
print(f"{len(passed)} round trips passed in Blender {bpy.app.version_string}")
