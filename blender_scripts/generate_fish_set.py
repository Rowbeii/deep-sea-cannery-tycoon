"""generate_fish_set.py - stylized low-poly fish set for Deep Sea Cannery Tycoon.

Run with:
    blender --background --python blender_scripts/generate_fish_set.py

Output (written next to this script, one FBX per fish):
    fish_sardine.fbx, fish_mackerel.fbx, fish_bluefin.fbx, fish_oarfish.fbx

Conventions
-----------
* Units are meters (Roblox: 1 stud = 0.28 m). Sizes approximate real fish.
* Every fish is centered on the origin (bounding-box centre at 0,0,0).
* The fish is authored in Blender with the head toward Blender -Y and up +Z,
  and exported with the standard FBX axis conversion (-Z forward, Y up), which
  lands it facing +Z with +Y up in the target frame (Roblox / Unity).
* Each fish has three material slots: Body, Fin, Eye.
* Each fish is asserted to be under 2500 triangles.
* Export writes the geometry in metres and the FBX header declares metres
  (UnitScaleFactor 100), so import in Roblox Studio with the 3D Importer's
  Scale Unit set to Meter (Factor 1.0). Studio converts metres at 25:7
  (1 stud = 0.28 m). Leaving the default Studs unit reads raw numbers as studs.

Species
-------
Sardine  - small slender bait fish, forked tail, single dorsal.
Mackerel - medium streamlined fish, two dorsal fins, small anal fin.
Bluefin  - large deep-bodied tuna, crescent tail, tall dorsal + finlets.
Oarfish  - very long ribbon fish, continuous dorsal crest, tiny tail.
"""

import math
import os

import bmesh
import bpy
from mathutils import Vector

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__)) if "__file__" in globals() else os.getcwd()

STUD_M = 0.28
MAX_TRIS = 2500

# Lengths are body lengths in meters; fins extend a little past them.
# All *_height / *_width values are meters. Fin values are fractions:
#   height -> of body height, back/sweep -> of body length, wing -> of body height.
SPECIES = {
    "Sardine": {
        "length": 0.22,
        "height": 0.050,
        "width": 0.026,
        "peak": 0.48,
        "tail_pow": 0.75,
        "head_pow": 1.15,
        "stations": 12,
        "radial": 8,
        "tail": {"back": 0.16, "up": 0.55, "down": 0.55, "notch": 0.45},
        "dorsals": [{"t_front": 0.66, "t_back": 0.55, "height": 0.55, "sweep": 0.05}],
        "anals": [{"t_front": 0.44, "t_back": 0.34, "height": 0.35, "sweep": 0.04}],
        "pectorals": {"t": 0.70, "wing": 0.75, "sweep": 0.06},
        "eye": {"t": 0.88, "radius": 0.10},
        "body_color": (0.62, 0.72, 0.78, 1.0),
    },
    "Mackerel": {
        "length": 0.42,
        "height": 0.105,
        "width": 0.052,
        "peak": 0.46,
        "tail_pow": 0.80,
        "head_pow": 1.15,
        "stations": 14,
        "radial": 8,
        "tail": {"back": 0.15, "up": 0.60, "down": 0.60, "notch": 0.50},
        "dorsals": [
            {"t_front": 0.68, "t_back": 0.58, "height": 0.55, "sweep": 0.05},
            {"t_front": 0.36, "t_back": 0.30, "height": 0.20, "sweep": 0.03},
        ],
        "anals": [{"t_front": 0.42, "t_back": 0.34, "height": 0.30, "sweep": 0.03}],
        "pectorals": {"t": 0.70, "wing": 0.60, "sweep": 0.05},
        "eye": {"t": 0.88, "radius": 0.09},
        "body_color": (0.22, 0.42, 0.55, 1.0),
    },
    "Bluefin": {
        "length": 1.10,
        "height": 0.29,
        "width": 0.15,
        "peak": 0.42,
        "tail_pow": 0.85,
        "head_pow": 1.00,
        "stations": 16,
        "radial": 10,
        "tail": {"back": 0.16, "up": 0.85, "down": 0.85, "notch": 0.65},
        "dorsals": [
            {"t_front": 0.66, "t_back": 0.56, "height": 0.50, "sweep": 0.05},
            {"t_front": 0.36, "t_back": 0.26, "height": 0.28, "sweep": 0.05},
        ],
        "anals": [{"t_front": 0.40, "t_back": 0.28, "height": 0.30, "sweep": 0.05}],
        "pectorals": {"t": 0.72, "wing": 0.60, "sweep": 0.10},
        "eye": {"t": 0.90, "radius": 0.07},
        "body_color": (0.11, 0.24, 0.42, 1.0),
    },
    "Oarfish": {
        "length": 2.20,
        "height": 0.12,
        "width": 0.055,
        "peak": 0.82,
        "tail_pow": 0.30,
        "head_pow": 0.90,
        "stations": 20,
        "radial": 8,
        "tail": {"back": 0.03, "up": 0.90, "down": 0.90, "notch": 0.20},
        "ribbon": {"t_front": 0.95, "t_back": 0.06, "height": 1.20, "steps": 18},
        "eye": {"t": 0.94, "radius": 0.18},
        "body_color": (0.72, 0.76, 0.80, 1.0),
    },
}


def reset_scene():
    bpy.ops.wm.read_factory_settings(use_empty=True)


def make_material(name, color, metallic=0.0, roughness=0.6):
    mat = bpy.data.materials.new(name)
    mat.use_nodes = True
    bsdf = mat.node_tree.nodes.get("Principled BSDF") if mat.node_tree else None
    if bsdf is not None:
        bsdf.inputs["Base Color"].default_value = color
        bsdf.inputs["Metallic"].default_value = metallic
        bsdf.inputs["Roughness"].default_value = roughness
    return mat


def new_face(bm, verts, material_index, smooth):
    try:
        face = bm.faces.new(verts)
    except ValueError:
        return None
    face.material_index = material_index
    face.smooth = smooth
    return face


def add_fin(bm, points, thickness, material_index, normal=None):
    """Builds a solid low-poly fin from a polygon fan, extruded along `normal`."""
    if len(points) < 3 or thickness <= 0.0:
        return
    if normal is None:
        normal = Vector((1.0, 0.0, 0.0))
    half = thickness * 0.5
    front = [bm.verts.new(p - normal * half) for p in points]
    back = [bm.verts.new(p + normal * half) for p in points]

    count = len(points)
    for i in range(1, count - 1):
        new_face(bm, (front[0], front[i], front[i + 1]), material_index, False)
        new_face(bm, (back[0], back[i + 1], back[i]), material_index, False)
    for i in range(count):
        a = i
        b = (i + 1) % count
        new_face(bm, (front[a], front[b], back[b], back[a]), material_index, False)


def add_eye(bm, center, radius, material_index):
    """Small octahedron eye, no bmesh op needed."""
    offsets = (
        Vector((1.0, 0.0, 0.0)),
        Vector((-1.0, 0.0, 0.0)),
        Vector((0.0, 0.0, 1.0)),
        Vector((0.0, 0.0, -1.0)),
        Vector((0.0, 1.0, 0.0)),
        Vector((0.0, -1.0, 0.0)),
    )
    verts = [bm.verts.new(center + offset * radius) for offset in offsets]
    faces = (
        (0, 2, 4),
        (0, 4, 3),
        (0, 3, 5),
        (0, 5, 2),
        (1, 4, 2),
        (1, 3, 4),
        (1, 5, 3),
        (1, 2, 5),
    )
    for a, b, c in faces:
        new_face(bm, (verts[a], verts[b], verts[c]), material_index, False)


def triangle_count(mesh):
    return sum(len(poly.vertices) - 2 for poly in mesh.polygons)


def mesh_size(mesh):
    mins = [min(v.co[i] for v in mesh.vertices) for i in range(3)]
    maxs = [max(v.co[i] for v in mesh.vertices) for i in range(3)]
    return [maxs[i] - mins[i] for i in range(3)]


def apply_box_uvs(bm, uv_layer):
    mins = [math.inf, math.inf, math.inf]
    maxs = [-math.inf, -math.inf, -math.inf]
    for vert in bm.verts:
        for axis in range(3):
            value = vert.co[axis]
            mins[axis] = min(mins[axis], value)
            maxs[axis] = max(maxs[axis], value)
    extent = max(maxs[axis] - mins[axis] for axis in range(3))
    if extent <= 0.0:
        extent = 1.0

    for face in bm.faces:
        n = face.normal
        ax, ay, az = abs(n.x), abs(n.y), abs(n.z)
        for loop in face.loops:
            co = loop.vert.co
            if az >= ax and az >= ay:
                u, v = co.x, co.y
            elif ax >= ay:
                u, v = co.y, co.z
            else:
                u, v = co.x, co.z
            loop[uv_layer].uv = (u / extent + 0.5, v / extent + 0.5)


def build_fish(name, spec):
    reset_scene()
    bm = bmesh.new()
    mat_body = 0
    mat_fin = 1
    mat_eye = 2

    length = spec["length"]
    height = spec["height"]
    width = spec["width"]
    peak = spec["peak"]
    tail_pow = spec["tail_pow"]
    head_pow = spec["head_pow"]

    def scale_at(t):
        t = min(max(t, 0.0), 1.0)
        if t <= peak:
            return (t / peak) ** tail_pow
        return ((1.0 - t) / (1.0 - peak)) ** head_pow

    def y_of(t):
        # t = 0 is the tail (+Y), t = 1 is the nose (-Y).
        return length * 0.5 - t * length

    def h_of(t):
        return height * scale_at(t)

    def w_of(t):
        return width * scale_at(t)

    def top(t):
        return Vector((0.0, y_of(t), h_of(t)))

    def bottom(t):
        return Vector((0.0, y_of(t), -h_of(t)))

    # Body: lofted elliptical rings closed by nose and tail tip caps.
    stations = spec["stations"]
    radial = spec["radial"]
    t_start, t_end = 0.05, 0.95
    rings = []
    for i in range(stations):
        t = t_start + (t_end - t_start) * (i / (stations - 1))
        y = y_of(t)
        h = h_of(t)
        w = w_of(t)
        ring = []
        for j in range(radial):
            angle = 2.0 * math.pi * j / radial
            ring.append(bm.verts.new((math.cos(angle) * w, y, math.sin(angle) * h)))
        rings.append(ring)

    for i in range(stations - 1):
        ring_a = rings[i]
        ring_b = rings[i + 1]
        for j in range(radial):
            jn = (j + 1) % radial
            new_face(bm, (ring_a[j], ring_a[jn], ring_b[jn], ring_b[j]), mat_body, True)

    tail_tip = bm.verts.new((0.0, y_of(0.0), 0.0))
    nose_tip = bm.verts.new((0.0, y_of(1.0), 0.0))
    for j in range(radial):
        jn = (j + 1) % radial
        new_face(bm, (tail_tip, rings[0][jn], rings[0][j]), mat_body, True)
        new_face(bm, (nose_tip, rings[-1][j], rings[-1][jn]), mat_body, True)

    thickness = max(0.0015, height * 0.05)

    # Caudal fin.
    tail = spec.get("tail")
    if tail is not None:
        root = Vector((0.0, y_of(0.04), 0.0))
        back = tail["back"] * length
        up = tail["up"] * height
        down = tail["down"] * height
        notch = tail["notch"] * back
        add_fin(
            bm,
            [
                root,
                Vector((0.0, root.y + back, up)),
                Vector((0.0, root.y + notch, 0.0)),
                Vector((0.0, root.y + back, -down)),
            ],
            thickness,
            mat_fin,
        )

    # Dorsal fins (0..n, each a swept triangle on the back).
    for dorsal in spec.get("dorsals", []):
        t_front = dorsal["t_front"]
        t_back = dorsal["t_back"]
        fin_height = dorsal["height"] * height
        sweep = dorsal["sweep"] * length
        base_front = top(t_front)
        base_back = top(t_back)
        tip = Vector((0.0, y_of(t_back) + sweep, max(base_front.z, base_back.z) + fin_height))
        add_fin(bm, [base_front, tip, base_back], thickness, mat_fin)

    # Anal fins (mirrored below the body).
    for anal in spec.get("anals", []):
        t_front = anal["t_front"]
        t_back = anal["t_back"]
        fin_height = anal["height"] * height
        sweep = anal["sweep"] * length
        base_front = bottom(t_front)
        base_back = bottom(t_back)
        tip = Vector((0.0, y_of(t_back) + sweep, -(abs(base_front.z) + fin_height)))
        add_fin(bm, [base_front, tip, base_back], thickness, mat_fin)

    # Pectoral fins on both flanks.
    pectoral = spec.get("pectorals")
    if pectoral is not None:
        t = pectoral["t"]
        wing = pectoral["wing"] * height
        sweep = pectoral["sweep"] * length
        y0 = y_of(t)
        w0 = w_of(t)
        z0 = -h_of(t) * 0.15
        for sign in (1.0, -1.0):
            root = Vector((sign * w0 * 0.85, y0, z0))
            mid = Vector((sign * (w0 + wing * 0.55), y0 + sweep * 0.4, z0 - wing * 0.35))
            tip = Vector((sign * (w0 + wing), y0 + sweep, z0 - wing * 0.1))
            add_fin(bm, [root, mid, tip], thickness * 0.7, mat_fin, normal=Vector((0.0, 0.0, 1.0)))

    # Continuous dorsal ribbon (oarfish).
    ribbon = spec.get("ribbon")
    if ribbon is not None:
        t_front = ribbon["t_front"]
        t_back = ribbon["t_back"]
        ribbon_height = ribbon["height"] * height
        steps = ribbon["steps"]
        points = [top(t_front)]
        for k in range(steps + 1):
            u = k / steps
            t = t_front + (t_back - t_front) * u
            falloff = 0.3 + 0.7 * math.sin(math.pi * u)
            points.append(Vector((0.0, y_of(t), h_of(t) + ribbon_height * falloff)))
        points.append(top(t_back))
        add_fin(bm, points, thickness * 0.8, mat_fin)

    # Eyes.
    eye = spec.get("eye")
    if eye is not None:
        t = eye["t"]
        radius = eye["radius"] * height
        y = y_of(t)
        w = w_of(t)
        z = h_of(t) * 0.25
        add_eye(bm, Vector((w * 0.8, y, z)), radius, mat_eye)
        add_eye(bm, Vector((-w * 0.8, y, z)), radius, mat_eye)

    bm.normal_update()
    bmesh.ops.recalc_face_normals(bm, faces=list(bm.faces))

    # Centre the bounding box on the origin.
    mins = Vector((math.inf, math.inf, math.inf))
    maxs = Vector((-math.inf, -math.inf, -math.inf))
    for vert in bm.verts:
        mins.x = min(mins.x, vert.co.x)
        mins.y = min(mins.y, vert.co.y)
        mins.z = min(mins.z, vert.co.z)
        maxs.x = max(maxs.x, vert.co.x)
        maxs.y = max(maxs.y, vert.co.y)
        maxs.z = max(maxs.z, vert.co.z)
    center = (mins + maxs) * 0.5
    for vert in bm.verts:
        vert.co -= center
    bm.normal_update()

    uv_layer = bm.loops.layers.uv.new("UVMap")
    apply_box_uvs(bm, uv_layer)

    mesh = bpy.data.meshes.new(name + "Mesh")
    bm.to_mesh(mesh)
    bm.free()
    mesh.update()

    tris = triangle_count(mesh)
    if tris >= MAX_TRIS:
        raise RuntimeError(f"{name} has {tris} triangles, expected fewer than {MAX_TRIS}")

    body_color = spec.get("body_color", (0.5, 0.6, 0.7, 1.0))
    mesh.materials.append(make_material(f"M_{name}_Body", body_color, 0.1, 0.45))
    mesh.materials.append(make_material(f"M_{name}_Fin", (body_color[0] * 0.7, body_color[1] * 0.7, body_color[2] * 0.75, 1.0), 0.0, 0.6))
    mesh.materials.append(make_material(f"M_{name}_Eye", (0.03, 0.03, 0.04, 1.0), 0.2, 0.15))

    obj = bpy.data.objects.new(name, mesh)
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
    for name, spec in SPECIES.items():
        obj, tris = build_fish(name, spec)
        filepath = os.path.join(SCRIPT_DIR, f"fish_{name.lower()}.fbx")
        export_fbx(obj, filepath)
        dims = mesh_size(obj.data)
        print(
            "[generate_fish_set] %s -> %s | %d tris | %.3f x %.3f x %.3f m (%.2f x %.2f x %.2f studs)"
            % (
                name,
                filepath,
                tris,
                dims[0],
                dims[1],
                dims[2],
                dims[0] / STUD_M,
                dims[1] / STUD_M,
                dims[2] / STUD_M,
            )
        )


if __name__ == "__main__":
    main()
