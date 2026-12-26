"""generate_can.py - low-poly beveled tin can for Deep Sea Cannery Tycoon.

Run with:
    blender --background --python blender_scripts/generate_can.py

Output:
    blender_scripts/can_mesh.fbx (written next to this script)

Conventions
-----------
* Units are meters. Roblox converts 1 stud = 0.28 m, so the default can is
  0.084 m diameter x 0.12 m tall (0.30 x 0.43 studs).
* The cylinder axis is Blender +Z (up); the object origin sits at the centre
  of the base, so the can stands on its bottom on the conveyor / shelf.
* Side faces (including the bevel rings) get a clean cylindrical UV unwrap:
  u runs 0..1 around the circumference with the seam hidden per face and v
  runs 0..1 from the bottom to the top, so a rectangular fish label texture
  maps onto the side with no distortion. Caps get a planar UV in 0..1.
* Two material slots are created for Roblox: "CanLabel" (side label) and
  "CanMetal" (lids).
* Export writes the geometry in metres and the FBX header declares metres
  (UnitScaleFactor 100), so import in Roblox Studio with the 3D Importer's
  Scale Unit set to Meter (Factor 1.0). Studio converts metres at 25:7
  (1 stud = 0.28 m), so the can arrives at 0.30 x 0.43 studs. Leaving the
  importer's default Studs unit reads the raw numbers as studs.
"""

import math
import os

import bmesh
import bpy
from mathutils import Vector

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__)) if "__file__" in globals() else os.getcwd()
OUTPUT_PATH = os.path.join(SCRIPT_DIR, "can_mesh.fbx")

STUD_M = 0.28

SEGMENTS = 16
RADIUS_M = 0.042
HEIGHT_M = 0.12
BEVEL_M = 0.004
MAX_TRIS = 800

EPS = 1e-5


def reset_scene():
    bpy.ops.wm.read_factory_settings(use_empty=True)


def make_material(name, color, metallic, roughness):
    mat = bpy.data.materials.new(name)
    mat.use_nodes = True
    bsdf = mat.node_tree.nodes.get("Principled BSDF") if mat.node_tree else None
    if bsdf is not None:
        bsdf.inputs["Base Color"].default_value = color
        bsdf.inputs["Metallic"].default_value = metallic
        bsdf.inputs["Roughness"].default_value = roughness
    return mat


def triangle_count(mesh):
    return sum(len(poly.vertices) - 2 for poly in mesh.polygons)


def mesh_size(mesh):
    mins = [min(v.co[i] for v in mesh.vertices) for i in range(3)]
    maxs = [max(v.co[i] for v in mesh.vertices) for i in range(3)]
    return [maxs[i] - mins[i] for i in range(3)]


def build_can():
    reset_scene()

    half_h = HEIGHT_M * 0.5
    bm = bmesh.new()

    bmesh.ops.create_cone(
        bm,
        cap_ends=True,
        cap_tris=False,
        segments=SEGMENTS,
        radius1=RADIUS_M,
        radius2=RADIUS_M,
        depth=HEIGHT_M,
    )

    # Bevel the top and bottom rim loops into chamfers.
    rim_edges = []
    for edge in bm.edges:
        v1, v2 = edge.verts
        if abs(abs(v1.co.z) - half_h) < EPS and abs(abs(v2.co.z) - half_h) < EPS:
            rim_edges.append(edge)
    bmesh.ops.bevel(
        bm,
        geom=rim_edges,
        offset=BEVEL_M,
        offset_type="OFFSET",
        segments=1,
        profile=0.5,
        affect="EDGES",
        clamp_overlap=True,
    )

    bm.normal_update()
    bmesh.ops.recalc_face_normals(bm, faces=list(bm.faces))

    zmin = min(v.co.z for v in bm.verts)
    zmax = max(v.co.z for v in bm.verts)
    zspan = max(zmax - zmin, EPS)

    # UVs: cylindrical on the side label, planar on the caps.
    uv_layer = bm.loops.layers.uv.new("UVMap")
    two_pi = math.pi * 2.0
    for face in bm.faces:
        normal = face.normal
        if abs(normal.z) < 0.85:
            # Side wall or rim chamfer -> cylindrical label mapping.
            face.material_index = 0
            face.smooth = True
            center = face.calc_center_median()
            center_angle = math.atan2(center.y, center.x)
            for loop in face.loops:
                co = loop.vert.co
                angle = math.atan2(co.y, co.x)
                delta = angle - center_angle
                while delta > math.pi:
                    delta -= two_pi
                while delta < -math.pi:
                    delta += two_pi
                u = (center_angle + delta) / two_pi + 0.5
                v = (co.z - zmin) / zspan
                # u is left unclamped: the column of the label next to the seam
                # legitimately needs u slightly past 1.0 to stay un-stretched.
                v = min(max(0.01 + v * 0.98, 0.0), 1.0)
                loop[uv_layer].uv = (u, v)
        else:
            # Lid / base -> planar cap mapping.
            face.material_index = 1
            face.smooth = False
            for loop in face.loops:
                co = loop.vert.co
                u = co.x / (2.0 * RADIUS_M) + 0.5
                v = co.y / (2.0 * RADIUS_M) + 0.5
                loop[uv_layer].uv = (min(max(u, 0.0), 1.0), min(max(v, 0.0), 1.0))

    # Move the origin to the centre of the base.
    for vert in bm.verts:
        vert.co.z += half_h

    mesh = bpy.data.meshes.new("CanMesh")
    bm.to_mesh(mesh)
    bm.free()
    mesh.update()

    tris = triangle_count(mesh)
    if tris >= MAX_TRIS:
        raise RuntimeError(f"Can has {tris} triangles, expected fewer than {MAX_TRIS}")

    mesh.materials.append(make_material("CanLabel", (0.78, 0.82, 0.85, 1.0), 0.1, 0.55))
    mesh.materials.append(make_material("CanMetal", (0.72, 0.74, 0.77, 1.0), 0.9, 0.3))

    obj = bpy.data.objects.new("Can", mesh)
    bpy.context.scene.collection.objects.link(obj)

    return obj, tris


def export_fbx(obj, filepath):
    # Select through the view layer directly so this works under --background
    # (no window or viewport context needed by an operator).
    for other in bpy.context.view_layer.objects:
        other.select_set(False)
    obj.select_set(True)
    bpy.context.view_layer.objects.active = obj
    # global_scale=1.0 + apply_unit_scale=True + FBX_SCALE_ALL stores vertices in
    # metres and sets the FBX UnitScaleFactor to 100 (1 unit = 1 m). The default
    # 'FBX_SCALE_NONE' instead bakes a x100 scale into the geometry, which is the
    # usual cause of 100x-too-big or 100x-too-small imports.
    result = bpy.ops.export_scene.fbx(
        filepath=filepath,
        use_selection=True,
        object_types={"MESH"},
        global_scale=1.0,
        apply_unit_scale=True,
        apply_scale_options="FBX_SCALE_ALL",
        axis_forward="-Z",
        axis_up="Y",
        bake_anim=False,
        mesh_smooth_type="FACE",
        use_mesh_modifiers=True,
        path_mode="AUTO",
        embed_textures=False,
    )
    if "FINISHED" not in result or not os.path.isfile(filepath):
        raise RuntimeError(f"FBX export did not write {filepath!r} (result: {result!r})")


def main():
    obj, tris = build_can()
    export_fbx(obj, OUTPUT_PATH)

    dims = mesh_size(obj.data)
    print("[generate_can] wrote", OUTPUT_PATH)
    print(f"[generate_can] triangles: {tris} (limit {MAX_TRIS})")
    print(
        "[generate_can] size: %.3f x %.3f x %.3f m (%.2f x %.2f x %.2f studs @ %.2f m/stud)"
        % (
            dims[0],
            dims[1],
            dims[2],
            dims[0] / STUD_M,
            dims[1] / STUD_M,
            dims[2] / STUD_M,
            STUD_M,
        )
    )


if __name__ == "__main__":
    main()
