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

# Names of the custom properties kept on objects and collections.
ID = "art3d_id"
SENT = "art3d_sent"
PLACED = "art3d_placed"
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
    """Blender rounds a little when it stores a place. What it stored is kept, to tell later
    whether anyone moved the object."""
    obj.matrix_world = matrix_of(entry)
    bpy.context.view_layer.update()
    obj[PLACED] = [value for row in obj.matrix_world for value in row]


def has_moved(obj):
    before = obj.get(PLACED)
    if before is None:
        return True
    now = [value for row in obj.matrix_world for value in row]
    return max(abs(a - b) for a, b in zip(before, now)) > 1e-6


def read_place(obj):
    place, turn, scale = (TURN.inverted() @ obj.matrix_world @ TURN).decompose()
    return {
        "position": list(place), "rotation": [turn.x, turn.y, turn.z, turn.w], "scale": list(scale),
    }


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
        center.hide_set(True)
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

def fingerprint(obj):
    return zlib.crc32(encode_mesh(read_mesh(obj.data)))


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
    here = {o[ID]: o for o in collection.all_objects if o.type == "MESH" and ID in o}
    known = json.loads(collection.get(KNOWN, "{}"))

    new, updated, kept = 0, 0, []
    for entry in index["objects"]:
        arrays, check = meshes[entry["id"]]
        origin = entry.get("sent") or {
            "mesh": check, **{k: entry[k] for k in ("position", "rotation", "scale")}}
        obj = here.get(entry["id"])
        if obj is None:
            obj = bpy.data.objects.new(entry["name"], bpy.data.meshes.new(entry["name"]))
            obj[ID] = entry["id"]
            obj.data.materials.append(clay_material())
            collection.objects.link(obj)
            fill_mesh(obj.data, arrays)
            place(obj, entry)
            new += 1
        else:
            before = known.get(entry["id"])
            changed_here = before is not None and fingerprint(obj) != before["mesh"]
            changed_there = before is None or check != before["mesh"]
            if changed_there:
                if changed_here:
                    # Both sides worked on it. Put Blender's version aside under its own name.
                    aside = obj.copy()
                    aside.data = obj.data.copy()
                    aside.name = entry["name"] + " (Blender version)"
                    del aside[ID]
                    collection.objects.link(aside)
                    aside.hide_set(True)
                    kept.append(aside.name)
                groups = None
                if len(obj.vertex_groups) and not same_faces(obj.data, arrays):
                    groups = read_weights(obj)
                    old_points = [v.co.copy() for v in obj.data.vertices]
                fill_mesh(obj.data, arrays)
                if groups:
                    carry_weights(obj, groups, old_points)
                updated += 1
            there_moved = before is None or any(
                entry[k] != before[k] for k in ("position", "rotation", "scale"))
            if there_moved:
                place(obj, entry)
                updated += 0 if changed_there else 1
        obj[SENT] = json.dumps(origin)
        set_mirror(obj, entry, collection)
        known[entry["id"]] = {**origin, "mirrors": entry["mirrors"]}
    collection[KNOWN] = json.dumps(known)

    parts = []
    if new:
        parts.append(f"{new} new")
    if updated:
        parts.append(f"{updated} updated")
    if kept:
        parts.append("changed on both sides, so Blender's version is kept as " + ", ".join(kept))
    return f"{index['title']}: " + (", ".join(parts) or "nothing had changed")


def send_piece(context, collection, path):
    """Writes the piece for the phone. Modifiers stay in Blender; the shape under them goes."""
    if context.mode != "OBJECT":
        # Edits made in edit mode reach the mesh only on the way out of it.
        bpy.ops.object.mode_set(mode="OBJECT")
    context.view_layer.update()
    known = json.loads(collection.get(KNOWN, "{}"))
    objects, files, seen = [], [], set()
    for obj in collection.all_objects:
        if obj.type != "MESH":
            continue
        if obj.hide_get() or not len(obj.data.polygons):
            # Put out of sight here, which doesn't mean it should go from the phone.
            if ID in obj:
                seen.add(obj[ID])
            continue
        key = obj.get(ID)
        # A copy made in Blender carries its original's ID along. It needs its own.
        if key is None or key in seen:
            key = str(uuid.uuid4()).upper()
            obj[ID] = key
            obj.pop(SENT, None)
            obj.pop(PLACED, None)
        seen.add(key)
        sent = json.loads(obj[SENT]) if SENT in obj else None
        data = encode_mesh(read_mesh(obj.data))
        where = {k: sent[k] for k in ("position", "rotation", "scale")} if sent and not has_moved(obj) \
            else read_place(obj)
        name = f"meshes/{key}.mesh"
        files.append((name, data))
        objects.append({
            "id": key, "name": obj.name, **where, "mesh": name,
            "mirrors": known[key]["mirrors"] if key in known else MIRROR in obj.modifiers,
            **({"sent": sent} if sent else {}),
        })
    if not objects:
        raise ValueError("There is nothing in this piece to send.")
    removed = {
        key: {k: before[k] for k in ("mesh", "position", "rotation", "scale")}
        for key, before in known.items() if key not in seen
    }
    index = {
        "format": FORMAT, "version": VERSION, "piece": collection[PIECE], "title": collection[TITLE],
        "objects": objects, "removed": removed, "floor": collection.get(FLOOR),
    }
    partial = path + ".partial"
    with zipfile.ZipFile(partial, "w", zipfile.ZIP_STORED) as archive:
        archive.writestr("exchange.json", json.dumps(index, indent=1))
        for name, data in files:
            archive.writestr(name, data)
    os.replace(partial, path)
    return f"Sent {len(objects)} shapes. Now open {os.path.basename(path)} on the phone."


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
        return {"FINISHED"}


class ART3D_OT_send(bpy.types.Operator, ExportHelper):
    """Save this piece as a file to open on the phone"""
    bl_idname = "art3d.send"
    bl_label = "Send back to phone"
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
    bpy.types.TOPBAR_MT_file_import.append(import_menu)
    bpy.types.TOPBAR_MT_file_export.append(export_menu)


def unregister():
    bpy.types.TOPBAR_MT_file_export.remove(export_menu)
    bpy.types.TOPBAR_MT_file_import.remove(import_menu)
    for cls in reversed(CLASSES):
        bpy.utils.unregister_class(cls)


if __name__ == "__main__":
    register()
