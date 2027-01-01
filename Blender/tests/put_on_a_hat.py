"""Does a little work in Blender on a piece the app sent, for the test that goes all the way
round: app, Blender, app.

    python put_on_a_hat.py FROM.art3d TO.art3d
"""

import importlib.util
import os
import sys

import bpy
from mathutils import Vector

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("art3d_link", os.path.join(HERE, "..", "art3d_link.py"))
link = importlib.util.module_from_spec(spec)
spec.loader.exec_module(link)

bpy.ops.wm.read_factory_settings(use_empty=True)
link.register()
assert bpy.ops.art3d.open(filepath=sys.argv[-2]) == {"FINISHED"}
piece = next(c for c in bpy.data.collections if link.PIECE in c)
shapes = [o for o in piece.objects if o.type == "MESH"]
corners = [o.matrix_world @ Vector(c) for o in shapes for c in o.bound_box]
top = max(c.z for c in corners)
size = (top - min(c.z for c in corners)) / 3


def add(make, name, color, **options):
    make(**options)
    shape = bpy.context.object
    shape.name = name
    for collection in shape.users_collection:
        collection.objects.unlink(shape)
    piece.objects.link(shape)
    layer = shape.data.color_attributes.new("Color", "BYTE_COLOR", "POINT")
    layer.data.foreach_set("color_srgb", color * len(shape.data.vertices))


# A top hat, which nothing in the app starts from.
tube = bpy.ops.mesh.primitive_cylinder_add
blue, red = (0.16, 0.2, 0.42, 1), (0.78, 0.2, 0.18, 1)
at = top - size * 0.42
add(tube, "Brim", blue, vertices=48, radius=size * 0.62, depth=size * 0.07, location=(0, 0, at))
add(tube, "Hat", blue, vertices=48, radius=size * 0.38, depth=size * 0.7, location=(0, 0, at + size * 0.35))
add(tube, "Band", red, vertices=48, radius=size * 0.395, depth=size * 0.14, location=(0, 0, at + size * 0.12))

bpy.context.view_layer.objects.active = shapes[0]
assert bpy.ops.art3d.send(filepath=sys.argv[-1]) == {"FINISHED"}
