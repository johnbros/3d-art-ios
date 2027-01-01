"""Moves pieces between the 3D Art app on an iPhone and Blender, and back again.

Importing an ordinary 3D file makes new objects next to the old ones, which loses every
modifier and rig set up so far. This add-on finds each object by the ID the phone gave it and
updates it where it stands.

It needs nothing but Blender, and never uses the network.
"""

bl_info = {
    "name": "3D Art link",
    "description": "Opens pieces from the 3D Art iPhone app, and sends them back",
    "version": (1, 0, 0),
    "blender": (4, 2, 0),
    "location": "File > Import and Export, and the 3D Art tab beside the 3D view",
    "category": "Import-Export",
}

import json
import os
import secrets
import struct
import uuid
import zipfile
import zlib

import bpy
import numpy as np
from bpy.props import StringProperty
from bpy_extras.io_utils import ExportHelper, ImportHelper
from mathutils import Matrix, Quaternion, Vector
from mathutils.kdtree import KDTree

FORMAT = "art3d-exchange"
VERSION = 1
MOST_BYTES = 2 << 30

# Names of the custom properties kept on objects and collections.
ID = "art3d_id"
PIECE = "art3d_piece"
TITLE = "art3d_title"
KNOWN = "art3d_known"
FLOOR = "art3d_floor"
MIRROR = "3D Art mirror"

# The phone counts up as y and toward you as z. Blender counts up as z and away from you as
# y. Swapping them only moves and negates numbers, so nothing is rounded.
TURN = Matrix(((1, 0, 0, 0), (0, 0, -1, 0), (0, 1, 0, 0), (0, 0, 0, 1)))


def to_blender(points):
    return np.stack((points[:, 0], -points[:, 2], points[:, 1]), axis=1)


def to_phone(points):
    return np.stack((points[:, 0], points[:, 2], -points[:, 1]), axis=1)


# ---- Mesh files: a short header, then named, checksummed blocks.

BLOCKS = {  # kind (1 float, 2 index, 3 byte), numbers in each
    "position": (1, 3), "faceOffset": (2, 1), "corner": (2, 1), "color": (3, 4), "surface": (3, 4),
}
TYPES = {1: np.dtype("<f4"), 2: np.dtype("<u4"), 3: np.dtype("u1")}


def encode_mesh(arrays):
    out = [b"A3DM", struct.pack("<II", 1, len(BLOCKS))]
    for name, (kind, width) in BLOCKS.items():
        raw = np.ascontiguousarray(arrays[name], dtype=TYPES[kind]).tobytes()
        out.append(name.encode().ljust(16, b"\0"))
        out.append(struct.pack("<IIQI", kind, width, len(raw), zlib.crc32(raw)))
        out.append(raw)
    return b"".join(out)


def decode_mesh(data):
    if data[:4] != b"A3DM":
        raise ValueError("This is not a mesh from the 3D Art app.")
    version, count = struct.unpack_from("<II", data, 4)
    if version > 1:
        raise ValueError("This piece comes from a newer version of the app. Update the add-on.")
    at, arrays = 12, {}
    for _ in range(count):
        name = data[at:at + 16].rstrip(b"\0").decode()
        kind, width, length, check = struct.unpack_from("<IIQI", data, at + 16)
        at += 36
        raw = data[at:at + length]
        at += length
        if len(raw) != length or zlib.crc32(raw) != check:
            raise ValueError("The file is damaged. Send it from the phone again.")
        if name in BLOCKS:
            values = np.frombuffer(raw, TYPES[kind])
            arrays[name] = values.reshape(-1, width) if width > 1 else values
    missing = [name for name in BLOCKS if name not in arrays]
    if missing:
        raise ValueError("The file is missing " + ", ".join(missing) + ".")
    # Blender takes what it is given, and wrong numbers here would crash it.
    points, starts, corners = len(arrays["position"]), arrays["faceOffset"].astype(np.int64), arrays["corner"]
    good = (
        len(starts) > 0 and starts[0] == 0 and starts[-1] == len(corners) and np.all(np.diff(starts) >= 3)
        and (len(corners) == 0 or corners.max() < points) and np.all(np.abs(arrays["position"]) <= 1e5)
        and len(arrays["color"]) == points and len(arrays["surface"]) == points)
    if not good:
        raise ValueError("The file is damaged. Send it from the phone again.")
    return arrays


# ---- Meshes in Blender.

SURFACE = ("art3d_roughness", "art3d_metal", ".sculpt_mask", "art3d_clear")


def same_faces(mesh, arrays):
    if len(mesh.vertices) != len(arrays["position"]) or len(mesh.loops) != len(arrays["corner"]):
        return False
    if len(mesh.polygons) != len(arrays["faceOffset"]) - 1:
        return False
    corners = np.empty(len(mesh.loops), np.int32)
    starts = np.empty(len(mesh.polygons), np.int32)
    mesh.loops.foreach_get("vertex_index", corners)
    mesh.polygons.foreach_get("loop_start", starts)
    return np.array_equal(corners, arrays["corner"]) and np.array_equal(starts, arrays["faceOffset"][:-1])


def write_attributes(mesh, arrays):
    color = mesh.color_attributes.get("Color")
    if color is None or color.domain != "POINT" or color.data_type != "BYTE_COLOR":
        if color is not None:
            mesh.color_attributes.remove(color)
        color = mesh.color_attributes.new("Color", "BYTE_COLOR", "POINT")
    color.data.foreach_set("color_srgb", (arrays["color"].astype(np.float32) / 255).ravel())
    for i, name in enumerate(SURFACE):
        layer = mesh.attributes.get(name)
        if layer is None:
            layer = mesh.attributes.new(name, "FLOAT", "POINT")
        layer.data.foreach_set("value", np.ascontiguousarray(arrays["surface"][:, i]).astype(np.float32) / 255)


def fill_mesh(mesh, arrays):
    """Puts the phone's points and faces into a Blender mesh, keeping the point order."""
    points = to_blender(arrays["position"]).astype(np.float32)
    if same_faces(mesh, arrays):
        # Shape keys hold their own copies of the points. Move them all alike.
        if mesh.shape_keys:
            old = np.empty(len(points) * 3, np.float32)
            mesh.vertices.foreach_get("co", old)
            move = points.ravel() - old
            for block in mesh.shape_keys.key_blocks:
                shape = np.empty(len(points) * 3, np.float32)
                block.data.foreach_get("co", shape)
                block.data.foreach_set("co", shape + move)
        mesh.vertices.foreach_set("co", points.ravel())
    else:
        mesh.clear_geometry()
        mesh.vertices.add(len(points))
        mesh.vertices.foreach_set("co", points.ravel())
        mesh.loops.add(len(arrays["corner"]))
        mesh.loops.foreach_set("vertex_index", arrays["corner"].astype(np.int32))
        mesh.polygons.add(len(arrays["faceOffset"]) - 1)
        mesh.polygons.foreach_set("loop_start", arrays["faceOffset"][:-1].astype(np.int32))
        mesh.update(calc_edges=True)
        mesh.polygons.foreach_set("use_smooth", np.ones(len(mesh.polygons), bool))
    write_attributes(mesh, arrays)
    mesh.update()


def read_bytes(values):
    return np.clip(np.rint(values * 255), 0, 255).astype(np.uint8)


def read_mesh(mesh):
    """The mesh as the phone stores it."""
    count = len(mesh.vertices)
    points = np.empty(count * 3, np.float32)
    mesh.vertices.foreach_get("co", points)
    corners = np.empty(len(mesh.loops), np.int32)
    mesh.loops.foreach_get("vertex_index", corners)
    starts = np.empty(len(mesh.polygons), np.int32)
    mesh.polygons.foreach_get("loop_start", starts)

    color = np.tile(np.array((196, 176, 160, 255), np.uint8), (count, 1))
    layer = mesh.color_attributes.get("Color") or mesh.color_attributes.active_color
    if layer is not None:
        values = np.empty(len(layer.data) * 4, np.float32)
        layer.data.foreach_get("color_srgb", values)
        values = values.reshape(-1, 4)
        if layer.domain == "POINT":
            color = read_bytes(values)
        else:
            # Colors on face corners are averaged onto the points they meet at.
            total, tally = np.zeros((count, 4), np.float32), np.zeros(count, np.float32)
            np.add.at(total, corners, values)
            np.add.at(tally, corners, 1)
            used = tally > 0
            color[used] = read_bytes(total[used] / tally[used, None])

    surface = np.tile(np.array((150, 0, 0, 0), np.uint8), (count, 1))
    for i, name in enumerate(SURFACE):
        layer = mesh.attributes.get(name)
        if layer is not None and layer.domain == "POINT" and layer.data_type == "FLOAT":
            values = np.empty(count, np.float32)
            layer.data.foreach_get("value", values)
            surface[:, i] = read_bytes(values)
    return {
        "position": to_phone(points.reshape(-1, 3)) + 0.0, "faceOffset": np.append(starts, len(corners)),
        "corner": corners, "color": color, "surface": surface,
    }


def read_weights(obj):
    """Every vertex group as points and weights, for moving onto new points."""
    groups = {g.index: (g.name, {}) for g in obj.vertex_groups}
    for v in obj.data.vertices:
        for g in v.groups:
            if g.group in groups:
                groups[g.group][1][v.index] = g.weight
    return [(name, weights) for name, weights in groups.values()]


def carry_weights(obj, groups, old_points):
    """Gives each new point the weights of the nearest old one."""
    tree = KDTree(len(old_points))
    for i, p in enumerate(old_points):
        tree.insert(p, i)
    tree.balance()
    nearest = [tree.find(v.co)[1] for v in obj.data.vertices]
    for name, weights in groups:
        group = obj.vertex_groups.get(name) or obj.vertex_groups.new(name=name)
        for v, old in enumerate(nearest):
            if old in weights:
                group.add((v,), weights[old], "REPLACE")


# ---- Placing.

def matrix_of(entry):
    x, y, z, w = entry["rotation"]
    phone = Matrix.LocRotScale(Vector(entry["position"]), Quaternion((w, x, y, z)), Vector(entry["scale"]))
    return TURN @ phone @ TURN.inverted()


def place(obj, entry):
    obj.matrix_world = matrix_of(entry)
    bpy.context.view_layer.update()


def matrix_values(obj):
    return [value for row in obj.matrix_world for value in row]


def close(a, b):
    """The same but for rounding, however far from the middle."""
    return len(a) == len(b) and all(abs(x - y) <= 1e-6 * max(1, abs(x), abs(y)) for x, y in zip(a, b))


def same_place(a, b):
    return a["mirrors"] == b["mirrors"] and all(close(a[k], b[k]) for k in ("position", "rotation", "scale"))


def read_place(obj, last):
    """Where an object is, in the phone's terms. Blender rounds a little when it stores a
    place, so one that nobody moved here is said to be exactly where it was."""
    if last and close(matrix_values(obj), last["matrix"]):
        where = {k: last["spot"][k] for k in ("position", "rotation", "scale")}
    else:
        place, turn, scale = (TURN.inverted() @ obj.matrix_world @ TURN).decompose()
        where = {"position": list(place), "rotation": [turn.x, turn.y, turn.z, turn.w], "scale": list(scale)}
    # To one side, the twin is a modifier, and it is gone if that was applied or taken off. In
    # the middle there is nothing to see it by, so it is as the phone said.
    aside = abs(where["position"][0]) > 1e-4
    where["mirrors"] = MIRROR in obj.modifiers if aside or not last else last["spot"]["mirrors"]
    return where


# ---- Versions.
#
# Every version of a shape, and of its place, has a name of its own and lists the versions it
# was made from. One can be replaced only by one that was made from it. So whatever order files
# are opened in, work that only one side has is never lost without a word. The phone follows
# the same rules, in Exchange.swift.
#
# What is known about each shape, by ID:
#   mesh, place    {"id": name, "seen": [names, latest last]}
#   print          a fingerprint of the mesh that goes with it
#   spot, matrix   the place, in the phone's terms and as Blender stored it
#   gone           the name of its deletion, once it was deleted here

def new_name():
    name = secrets.token_hex(8)
    MADE.add(name)
    return name


def add_seen(version, names):
    new = set(names)
    version["seen"] = ([s for s in version["seen"] if s not in new]
                       + [n for n in names if n != version["id"]])[-200:]


def join(version, other):
    add_seen(version, other["seen"] + [other["id"]])


def advance(version):
    old = version["id"]
    version["id"] = new_name()
    add_seen(version, [old])


def includes(version, name):
    return version["id"] == name or name in version["seen"]


# Undo in Blender also takes back what was written down about a file that had already been
# sent. Versions sent while Blender is open are kept here as well, and the names made here.
GIVEN = {}
MADE = set()


@bpy.app.handlers.persistent
def forget_given(*_):
    """Another file was opened, or this one from before it was last saved. What had been sent
    meanwhile may be missing here, and the phone has to know that."""
    GIVEN.clear()
    MADE.clear()


def look(obj, last, key):
    """What is known about an object as it is now. Whatever changed gets a new name."""
    check, where = zlib.crc32(encode_mesh(read_mesh(obj.data))), read_place(obj, last)
    if last is None:
        now = {"mesh": {"id": new_name(), "seen": []}, "place": {"id": new_name(), "seen": []}}
    else:
        now = {part: {"id": last[part]["id"], "seen": list(last[part]["seen"])} for part in ("mesh", "place")}
        if check != last["print"]:
            advance(now["mesh"])
        if not same_place(where, last["spot"]):
            advance(now["place"])
        elif close(matrix_values(obj), last["matrix"]):
            where = last["spot"]
        if last.get("gone"):
            # It was deleted and came back.
            add_seen(now["mesh"], [last["gone"]])
            add_seen(now["place"], [last["gone"]])
    for part in ("mesh", "place"):
        # Only what was made here. When undo took back something from the phone, what is here
        # was not made from that.
        given = [v["id"] for v in GIVEN.get((key, part), []) if not includes(now[part], v["id"]) and all(
            n in MADE or includes(now[part], n) for n in (v["id"], *v["seen"]))]
        if given:
            if last is not None and now[part]["id"] == last[part]["id"]:
                # Taken back with undo after it went out, which is a change of its own.
                advance(now[part])
            add_seen(now[part], given)
    for name in GIVEN.get((key, "gone"), []):
        # Its deletion was sent, and then taken back.
        add_seen(now["mesh"], [name])
        add_seen(now["place"], [name])
    return {**now, "print": check, "spot": where, "matrix": matrix_values(obj)}


def compare(mine, theirs, same):
    """"same", "take" or "ask", by the same rules as MergePlan.compare on the phone."""
    if same:
        return "same"
    newer, older = includes(theirs, mine["id"]), includes(mine, theirs["id"])
    if newer != older:
        return "take" if newer else "same"
    return "ask"


def set_mirror(obj, entry, collection):
    """A shape standing to one side has a twin on the other, as a modifier, so both change
    together here too."""
    modifier = obj.modifiers.get(MIRROR)
    wanted = entry["mirrors"] and abs(entry["position"][0]) > 1e-4
    if not wanted:
        if modifier:
            obj.modifiers.remove(modifier)
        return
    center = next((o for o in collection.objects if o.type == "EMPTY" and o.get("art3d_center")), None)
    if center is None:
        center = bpy.data.objects.new("Mirror center", None)
        center["art3d_center"] = True
        center.empty_display_size = 0.2
        collection.objects.link(center)
        hide(center)
    if modifier is None:
        modifier = obj.modifiers.new(MIRROR, "MIRROR")
        # First, so a rig or anything else added later sees both sides.
        obj.modifiers.move(len(obj.modifiers) - 1, 0)
    modifier.mirror_object = center
    modifier.use_mirror_merge = False


def clay_material():
    material = bpy.data.materials.get("3D Art clay")
    if material is None:
        material = bpy.data.materials.new("3D Art clay")
        if hasattr(material, "use_nodes"):
            material.use_nodes = True
        nodes, links = material.node_tree.nodes, material.node_tree.links
        shader = next(n for n in nodes if n.type == "BSDF_PRINCIPLED")
        for name, socket, output in (
            ("Color", "Base Color", "Color"), ("art3d_roughness", "Roughness", "Fac"),
            ("art3d_metal", "Metallic", "Fac"), ("art3d_clear", "Transmission Weight", "Fac"),
        ):
            node = nodes.new("ShaderNodeAttribute")
            node.attribute_name = name
            links.new(node.outputs[output], shader.inputs[socket])
    return material


# ---- Opening and sending back.

def read_piece(path):
    with zipfile.ZipFile(path) as archive:
        try:
            index = json.loads(archive.read("exchange.json"))
        except KeyError:
            raise ValueError("This file is not from the 3D Art app.") from None
        if index.get("format") != FORMAT:
            raise ValueError("This file is not from the 3D Art app.")
        if index["version"] > VERSION:
            raise ValueError("This piece comes from a newer version of the app. Update the add-on.")
        names = [e["mesh"] for e in index["objects"]]
        if len(set(names)) < len(names) or sum(archive.getinfo(n).file_size for n in names) > MOST_BYTES:
            raise ValueError("The file is damaged or too big.")
        meshes = {e["id"]: archive.read(e["mesh"]) for e in index["objects"]}
    return index, {key: (decode_mesh(data), zlib.crc32(data)) for key, data in meshes.items()}


def piece_collection(piece):
    return next((c for c in bpy.data.collections if c.get(PIECE) == piece), None)


def open_piece(context, path):
    """Brings a piece in, or up to date. Returns what happened, in words."""
    index, meshes = read_piece(path)
    if context.mode != "OBJECT":
        bpy.ops.object.mode_set(mode="OBJECT")
    collection = piece_collection(index["piece"])
    if collection is None:
        collection = bpy.data.collections.new(index["title"])
        collection[PIECE] = index["piece"]
        context.scene.collection.children.link(collection)
    collection[TITLE] = index["title"]
    if index.get("floor") is not None:
        collection[FLOOR] = index["floor"]
    here = {}
    for o in collection.all_objects:
        # A copy made here carries its original's ID along. The original comes first.
        if o.type == "MESH" and ID in o:
            here.setdefault(o[ID], o)
    known = json.loads(collection.get(KNOWN, "{}"))

    # All of them before any changes, because moving one brings along whatever is parented to it.
    context.view_layer.update()
    looks = {key: look(obj, known.get(key), key) for key, obj in here.items()}
    stand = {key: obj.matrix_world.copy() for key, obj in here.items()}

    hidden = []
    new, updated, gone, back, kept, reshaped = 0, 0, 0, [], [], []
    for entry in index["objects"]:
        key = entry["id"]
        arrays, check = meshes[key]
        where = {k: entry[k] for k in ("position", "rotation", "scale", "mirrors")}
        theirs = {"mesh": entry["meshVersion"], "place": entry["placeVersion"]}
        obj, last = here.get(key), known.get(key)
        if obj is None:
            if last:
                last["gone"] = last.get("gone") or new_name()
                if not any(includes(theirs[part], last["gone"]) for part in theirs):
                    if all(includes(last[part], theirs[part]["id"]) for part in theirs):
                        # Deleted here, and the phone did nothing to it since.
                        gone += 1
                        continue
                    back.append(entry["name"])
                for part in theirs:
                    join(theirs[part], last[part])
                    add_seen(theirs[part], [last["gone"]])
            obj = bpy.data.objects.new(entry["name"], bpy.data.meshes.new(entry["name"]))
            obj[ID] = key
            obj.data.materials.append(clay_material())
            collection.objects.link(obj)
            fill_mesh(obj.data, arrays)
            place(obj, entry)
            set_mirror(obj, entry, collection)
            new += 1
            known[key] = {**theirs, "print": check, "spot": where, "matrix": matrix_values(obj)}
        else:
            mine = looks[key]
            shape = compare(mine["mesh"], theirs["mesh"], mine["print"] == check)
            spot = compare(mine["place"], theirs["place"], same_place(mine["spot"], where))
            if "ask" in (shape, spot):
                # Both sides worked on it. Put Blender's version aside under its own name.
                kept.append(put_aside(obj, collection, entry["name"] + " (Blender version)"))
            if shape != "same":
                changed_faces = not same_faces(obj.data, arrays)
                extras = obj.data.shape_keys or len(obj.data.uv_layers) or len(obj.data.materials) > 1
                if changed_faces and extras and shape != "ask":
                    # These belong to the old faces and can't follow onto new ones.
                    reshaped.append(put_aside(obj, collection, entry["name"] + " (before new faces)"))
                groups = None
                if changed_faces and len(obj.vertex_groups):
                    groups = read_weights(obj)
                    old_points = [v.co.copy() for v in obj.data.vertices]
                if changed_faces and obj.data.shape_keys:
                    obj.shape_key_clear()
                if obj.data.users > 1:
                    # Shared with a linked copy, which is a shape of its own on the phone.
                    obj.data = obj.data.copy()
                fill_mesh(obj.data, arrays)
                if groups:
                    carry_weights(obj, groups, old_points)
            if spot != "same":
                place(obj, entry)
                stand[key] = obj.matrix_world.copy()
                set_mirror(obj, entry, collection)
                mine["spot"] = where
            if shape != "same":
                mine["print"] = check
            if shape != "same" or spot != "same":
                updated += 1
            for part, outcome in (("mesh", shape), ("place", spot)):
                if outcome != "same":
                    mine[part], theirs[part] = theirs[part], mine[part]
                join(mine[part], theirs[part])
            known[key] = mine
    for key, theirs in (index.get("removed") or {}).items():
        obj, mine = here.get(key), looks.get(key)
        if obj is None or is_hidden(obj) or any(includes(mine[part], theirs["gone"]) for part in ("mesh", "place")):
            continue
        if all(includes(theirs[part], mine[part]["id"]) for part in ("mesh", "place")):
            # Deleted on the phone. It may have work on it that only Blender has, like a rig, so
            # it is only put out of sight. Once shown again, it goes back to the phone.
            add_seen(mine["mesh"], [theirs["gone"]])
            add_seen(mine["place"], [theirs["gone"]])
            known[key] = mine
            hide(obj)
            hidden.append(obj.name)

    def depth(obj):
        return 1 + depth(obj.parent) if obj.parent else 0

    for key in sorted(stand, key=lambda k: depth(here[k])):
        obj = here[key]
        if not close(matrix_values(obj), [value for row in stand[key] for value in row]):
            obj.matrix_world = stand[key]
            context.view_layer.update()
        if known.get(key) is looks[key]:
            known[key]["matrix"] = matrix_values(obj)
    collection[KNOWN] = json.dumps(known)

    # So that what is added next belongs to the piece, and goes back with it.
    layer = find_layer(context.view_layer.layer_collection, collection)
    if layer:
        context.view_layer.active_layer_collection = layer
    for obj in context.selected_objects:
        obj.select_set(False)

    parts = []
    if new:
        parts.append(f"{new} new")
    if updated:
        parts.append(f"{updated} updated")
    if back:
        parts.append("you had deleted " + ", ".join(back) + ", but the phone changed it, so it is back")
    if hidden:
        parts.append("deleted on the phone, so hidden here: " + ", ".join(hidden))
    if gone:
        parts.append(f"{gone} you deleted here left out")
    if kept:
        parts.append("changed on both sides, so Blender's version is kept, hidden, as " + ", ".join(kept))
    if reshaped:
        parts.append("the phone gave it new faces, so the old one is kept, hidden, as " + ", ".join(reshaped))
    return f"{index['title']}: " + (", ".join(parts) or "nothing had changed")


def put_aside(obj, collection, name):
    """Keeps a hidden copy of an object that is about to be replaced."""
    aside = obj.copy()
    aside.data = obj.data.copy()
    aside.name = name
    del aside[ID]
    collection.objects.link(aside)
    hide(aside)
    return aside.name


def hide(obj):
    try:
        obj.hide_set(True)
    except RuntimeError:
        # Its whole collection is switched off in this view.
        obj.hide_viewport = True


def is_hidden(obj):
    return obj.hide_viewport or obj.hide_get()


def find_layer(layer, collection):
    if layer.collection == collection:
        return layer
    for child in layer.children:
        found = find_layer(child, collection)
        if found:
            return found
    return None


def send_piece(context, collection, path):
    """Writes the piece for the phone. Modifiers stay in Blender; the shape under them goes."""
    if context.mode != "OBJECT":
        # Edits made in edit mode reach the mesh only on the way out of it.
        bpy.ops.object.mode_set(mode="OBJECT")
    context.view_layer.update()
    # Something selected that is in no piece was most likely made for this one.
    homes = [c for c in bpy.data.collections if PIECE in c]
    for obj in context.selected_objects:
        if obj.type == "MESH" and not any(obj.name in c.all_objects for c in homes):
            collection.objects.link(obj)
    known = json.loads(collection.get(KNOWN, "{}"))
    objects, files, seen, skipped = [], [], set(), []
    for obj in collection.all_objects:
        if obj.type != "MESH":
            if obj.type != "EMPTY" and not is_hidden(obj):
                skipped.append(obj.name)
            continue
        if is_hidden(obj) or not len(obj.data.polygons):
            # Put out of sight here, which doesn't mean it should go from the phone.
            if ID in obj:
                seen.add(obj[ID])
            continue
        key = obj.get(ID)
        # A copy made in Blender, or something from another piece, carries an ID that isn't
        # its own here.
        if key is None or key in seen or key not in known:
            # The same one again if Blender was closed without saving after the last time.
            key = str(uuid.uuid5(uuid.UUID(collection[PIECE]), obj.name)).upper()
            if key in seen or key in known:
                key = str(uuid.uuid4()).upper()
            obj[ID] = key
        seen.add(key)
        data = encode_mesh(read_mesh(obj.data))
        now = look(obj, known.get(key), key)
        known[key] = now
        name = f"meshes/{key}.mesh"
        files.append((name, data))
        objects.append({
            "id": key, "name": obj.name, **now["spot"], "mesh": name, "meshVersion": now["mesh"],
            "placeVersion": now["place"],
        })
    removed = {}
    for key, was in known.items():
        if key not in seen:
            was["gone"] = was.get("gone") or new_name()
            removed[key] = {part: was[part] for part in ("mesh", "place", "gone")}
    if not objects:
        raise ValueError("There is nothing in this piece to send.")
    index = {
        "format": FORMAT, "version": VERSION, "piece": collection[PIECE], "title": collection[TITLE],
        "objects": objects, "removed": removed,
        "floor": collection.get(FLOOR),
    }
    partial = path + ".partial"
    with zipfile.ZipFile(partial, "w", zipfile.ZIP_STORED) as archive:
        archive.writestr("exchange.json", json.dumps(index, indent=1))
        for name, data in files:
            archive.writestr(name, data)
    os.replace(partial, path)
    # Only now has it gone.
    for entry in objects:
        for part, name in (("mesh", "meshVersion"), ("place", "placeVersion")):
            given = GIVEN.setdefault((entry["id"], part), [])
            if all(v["id"] != entry[name]["id"] for v in given):
                given.append(json.loads(json.dumps(entry[name])))
    for key, was in removed.items():
        if was["gone"] not in GIVEN.setdefault((key, "gone"), []):
            GIVEN[(key, "gone")].append(was["gone"])
    collection[KNOWN] = json.dumps(known)
    count = "1 shape" if len(objects) == 1 else f"{len(objects)} shapes"
    left_out = f" Left out, because only meshes can go: {', '.join(skipped)}." if skipped else ""
    return f"Saved {count}.{left_out} Now send {os.path.basename(path)} to the phone and open it there."


def start_piece(context):
    """Turns what is selected into a piece the phone can open."""
    chosen = [o for o in context.selected_objects if o.type == "MESH"]
    if not chosen:
        raise ValueError("Select the shapes to send first.")
    title = os.path.splitext(bpy.path.basename(bpy.data.filepath))[0] or "From Blender"
    collection = bpy.data.collections.new(title)
    collection[PIECE] = str(uuid.uuid4()).upper()
    collection[TITLE] = title
    context.scene.collection.children.link(collection)
    for obj in chosen:
        collection.objects.link(obj)
    return collection


def active_piece(context):
    """The piece the active object is in, or the only one there is."""
    pieces = [c for c in bpy.data.collections if PIECE in c]
    active = context.view_layer.objects.active
    if active is not None:
        for piece in pieces:
            if active.name in piece.all_objects:
                return piece
    return pieces[0] if len(pieces) == 1 else None


class ART3D_OT_open(bpy.types.Operator, ImportHelper):
    """Open a piece sent from the phone. Shapes already here are updated where they stand"""
    bl_idname = "art3d.open"
    bl_label = "Open from phone"
    bl_options = {"UNDO"}
    filename_ext = ".art3d"
    filter_glob: StringProperty(default="*.art3d", options={"HIDDEN"})

    def execute(self, context):
        try:
            self.report({"INFO"}, open_piece(context, self.filepath))
        except (ValueError, OSError, zipfile.BadZipFile) as problem:
            self.report({"ERROR"}, str(problem))
            return {"CANCELLED"}
        except (AttributeError, KeyError, TypeError, struct.error):
            self.report({"ERROR"}, "The file is damaged. Send it from the phone again.")
            return {"CANCELLED"}
        return {"FINISHED"}


class ART3D_OT_send(bpy.types.Operator, ExportHelper):
    """Save this piece as a file to open on the phone"""
    bl_idname = "art3d.send"
    bl_label = "Save for phone"
    bl_options = {"UNDO"}
    filename_ext = ".art3d"
    filter_glob: StringProperty(default="*.art3d", options={"HIDDEN"})

    def invoke(self, context, event):
        piece = active_piece(context)
        if piece is not None:
            self.filepath = piece[TITLE] + ".art3d"
        return ExportHelper.invoke(self, context, event)

    def execute(self, context):
        try:
            piece = active_piece(context) or start_piece(context)
            self.report({"INFO"}, send_piece(context, piece, self.filepath))
        except (ValueError, OSError) as problem:
            self.report({"ERROR"}, str(problem))
            return {"CANCELLED"}
        return {"FINISHED"}


class ART3D_PT_panel(bpy.types.Panel):
    bl_label = "3D Art"
    bl_idname = "ART3D_PT_panel"
    bl_space_type = "VIEW_3D"
    bl_region_type = "UI"
    bl_category = "3D Art"

    def draw(self, context):
        piece = active_piece(context)
        layout = self.layout
        if piece is not None:
            layout.label(text=piece[TITLE], icon="OUTLINER_COLLECTION")
        layout.operator(ART3D_OT_open.bl_idname, icon="IMPORT")
        layout.operator(ART3D_OT_send.bl_idname, icon="EXPORT")


def import_menu(self, context):
    self.layout.operator(ART3D_OT_open.bl_idname, text="3D Art piece (.art3d)")


def export_menu(self, context):
    self.layout.operator(ART3D_OT_send.bl_idname, text="3D Art piece (.art3d)")


CLASSES = (ART3D_OT_open, ART3D_OT_send, ART3D_PT_panel)


def register():
    for cls in CLASSES:
        bpy.utils.register_class(cls)
    bpy.app.handlers.load_post.append(forget_given)
    bpy.types.TOPBAR_MT_file_import.append(import_menu)
    bpy.types.TOPBAR_MT_file_export.append(export_menu)


def unregister():
    bpy.types.TOPBAR_MT_file_export.remove(export_menu)
    bpy.types.TOPBAR_MT_file_import.remove(import_menu)
    bpy.app.handlers.load_post.remove(forget_given)
    for cls in reversed(CLASSES):
        bpy.utils.unregister_class(cls)


if __name__ == "__main__":
    register()
