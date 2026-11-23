#!/usr/bin/env python3
"""Generate TestFilm/TestFilm.blend for Shot Review automated and manual testing.

Run with:
    BLENDER_USER_RESOURCES="$PWD/.blender-test" \\
        /Applications/Blender.app/Contents/MacOS/Blender -b --factory-startup \\
        --python Tools/make_test_film.py
"""

from __future__ import annotations

import math
import os
import sys
from pathlib import Path

import bpy
from mathutils import Vector


def srgb_to_linear(c: float) -> float:
    if c <= 0.04045:
        return c / 12.92
    return ((c + 0.055) / 1.055) ** 2.4


def hex_to_linear_rgba(hex_str: str, alpha: float = 1.0) -> tuple[float, float, float, float]:
    h = hex_str.lstrip("#")
    r = srgb_to_linear(int(h[0:2], 16) / 255.0)
    g = srgb_to_linear(int(h[2:4], 16) / 255.0)
    b = srgb_to_linear(int(h[4:6], 16) / 255.0)
    return (r, g, b, alpha)


def clear_scene() -> None:
    bpy.ops.wm.read_factory_settings(use_empty=True)


def ensure_node_tree(id_block):
    if hasattr(id_block, "use_nodes"):
        try:
            id_block.use_nodes = True
        except Exception:
            pass
    return id_block.node_tree


def make_principled_material(
    name: str,
    base_color: tuple[float, float, float, float],
    metallic: float = 0.0,
    roughness: float = 0.4,
    emission_color: tuple[float, float, float, float] | None = None,
    emission_strength: float = 0.0,
) -> bpy.types.Material:
    mat = bpy.data.materials.new(name=name)
    nt = ensure_node_tree(mat)
    nt.nodes.clear()

    out = nt.nodes.new("ShaderNodeOutputMaterial")
    out.location = (300, 0)

    bsdf = nt.nodes.new("ShaderNodeBsdfPrincipled")
    bsdf.location = (0, 0)
    bsdf.inputs["Base Color"].default_value = base_color
    bsdf.inputs["Metallic"].default_value = metallic
    bsdf.inputs["Roughness"].default_value = roughness
    if emission_color is not None and emission_strength > 0.0:
        if "Emission Color" in bsdf.inputs:
            bsdf.inputs["Emission Color"].default_value = emission_color
        if "Emission Strength" in bsdf.inputs:
            bsdf.inputs["Emission Strength"].default_value = emission_strength

    nt.links.new(bsdf.outputs["BSDF"], out.inputs["Surface"])
    return mat


def make_emission_material(
    name: str,
    color: tuple[float, float, float, float],
    strength: float = 5.0,
) -> bpy.types.Material:
    mat = bpy.data.materials.new(name=name)
    nt = ensure_node_tree(mat)
    nt.nodes.clear()

    out = nt.nodes.new("ShaderNodeOutputMaterial")
    out.location = (260, 0)

    emit = nt.nodes.new("ShaderNodeEmission")
    emit.location = (0, 0)
    emit.inputs["Color"].default_value = color
    emit.inputs["Strength"].default_value = strength

    nt.links.new(emit.outputs["Emission"], out.inputs["Surface"])
    return mat


def setup_world(scene: bpy.types.Scene) -> None:
    world = bpy.data.worlds.new("StudioNavyWorld")
    scene.world = world
    nt = ensure_node_tree(world)
    nt.nodes.clear()

    out = nt.nodes.new("ShaderNodeOutputWorld")
    out.location = (260, 0)

    bg = nt.nodes.new("ShaderNodeBackground")
    bg.location = (0, 0)
    # Low-key dark navy studio background (#05070B)
    bg.inputs["Color"].default_value = hex_to_linear_rgba("#05070B")
    bg.inputs["Strength"].default_value = 1.0

    nt.links.new(bg.outputs["Background"], out.inputs["Surface"])


def setup_render_and_color(scene: bpy.types.Scene) -> None:
    # Exact 23.976 fps (24000 / 1001) at 1920x1080, frames 1-144
    scene.render.resolution_x = 1920
    scene.render.resolution_y = 1080
    scene.render.resolution_percentage = 100
    scene.render.fps = 24
    scene.render.fps_base = 1.001
    scene.frame_start = 1
    scene.frame_end = 144
    scene.frame_set(1)

    available_engines = {
        item.identifier
        for item in scene.render.bl_rna.properties["engine"].enum_items
    }
    if "BLENDER_EEVEE" in available_engines:
        scene.render.engine = "BLENDER_EEVEE"
    elif "CYCLES" in available_engines:
        scene.render.engine = "CYCLES"

    # AgX color management with safe look fallback
    try:
        scene.view_settings.view_transform = "AgX"
    except Exception:
        pass

    for candidate_look in (
        "AgX - Medium High Contrast",
        "Medium High Contrast",
        "AgX - Punchy",
        "None",
    ):
        try:
            scene.view_settings.look = candidate_look
            break
        except Exception:
            continue


def build_product_standin(scene: bpy.types.Scene) -> bpy.types.Object:
    collection = scene.collection

    mat_chassis = make_principled_material(
        "AnodizedChassis",
        base_color=hex_to_linear_rgba("#181C24"),
        metallic=0.88,
        roughness=0.28,
    )
    mat_metal = make_principled_material(
        "BrushedMetal",
        base_color=hex_to_linear_rgba("#C2C9D6"),
        metallic=0.96,
        roughness=0.22,
    )
    mat_accent = make_principled_material(
        "ElectricBlueAccent",
        base_color=hex_to_linear_rgba("#2F6BFF"),
        metallic=0.1,
        roughness=0.15,
        emission_color=hex_to_linear_rgba("#2F6BFF"),
        emission_strength=6.0,
    )
    mat_floor = make_principled_material(
        "StudioFloor",
        base_color=hex_to_linear_rgba("#070A10"),
        metallic=0.05,
        roughness=0.38,
    )

    # Studio floor plane
    bpy.ops.mesh.primitive_plane_add(size=18.0, location=(0.0, 0.0, 0.0))
    floor = bpy.context.active_object
    floor.name = "StudioFloor"
    floor.data.materials.append(mat_floor)

    # Product chassis (rounded/beveled box)
    bpy.ops.mesh.primitive_cube_add(size=1.0, location=(0.0, 0.0, 0.34))
    chassis = bpy.context.active_object
    chassis.name = "ProductChassis"
    chassis.scale = (1.6, 0.92, 0.64)
    bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
    bevel = chassis.modifiers.new(name="Bevel", type="BEVEL")
    bevel.width = 0.065
    bevel.segments = 5
    bevel.limit_method = "NONE"
    bpy.ops.object.shade_smooth()
    chassis.data.materials.append(mat_chassis)

    # Brushed metal cylinder (hero machined dial/port)
    bpy.ops.mesh.primitive_cylinder_add(
        vertices=64,
        radius=0.30,
        depth=0.52,
        location=(0.56, 0.14, 0.72),
    )
    cylinder = bpy.context.active_object
    cylinder.name = "BrushedCylinder"
    cyl_bevel = cylinder.modifiers.new(name="Bevel", type="BEVEL")
    cyl_bevel.width = 0.025
    cyl_bevel.segments = 4
    bpy.ops.object.shade_smooth()
    cylinder.data.materials.append(mat_metal)

    # Emissive electric-blue (#2F6BFF) accent strip across the front face
    bpy.ops.mesh.primitive_cube_add(size=1.0, location=(-0.12, -0.465, 0.36))
    strip = bpy.context.active_object
    strip.name = "AccentStrip"
    strip.scale = (1.18, 0.035, 0.055)
    bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
    strip_bevel = strip.modifiers.new(name="Bevel", type="BEVEL")
    strip_bevel.width = 0.008
    strip_bevel.segments = 3
    bpy.ops.object.shade_smooth()
    strip.data.materials.append(mat_accent)

    # Target empty at hero center for camera tracking
    target = bpy.data.objects.new("ProductTarget", None)
    target.empty_display_type = "PLAIN_AXES"
    target.location = (0.05, 0.0, 0.42)
    collection.objects.link(target)

    return target


def add_area_light(
    scene: bpy.types.Scene,
    name: str,
    location: tuple[float, float, float],
    target: bpy.types.Object,
    energy: float,
    size: float,
    size_y: float | None = None,
    color: tuple[float, float, float] = (1.0, 1.0, 1.0),
) -> bpy.types.Object:
    light_data = bpy.data.lights.new(name=name, type="AREA")
    light_data.energy = energy
    light_data.color = color
    if size_y is not None:
        light_data.shape = "RECTANGLE"
        light_data.size = size
        light_data.size_y = size_y
    else:
        light_data.shape = "SQUARE"
        light_data.size = size

    light_obj = bpy.data.objects.new(name=name, object_data=light_data)
    light_obj.location = location
    scene.collection.objects.link(light_obj)

    direction = Vector(target.location) - Vector(location)
    light_obj.rotation_euler = direction.to_track_quat("-Z", "Y").to_euler()
    return light_obj


def setup_lights(scene: bpy.types.Scene, target: bpy.types.Object) -> None:
    # Soft studio key light
    add_area_light(
        scene,
        name="KeyLight",
        location=(-2.8, -3.2, 2.7),
        target=target,
        energy=160.0,
        size=2.6,
        size_y=1.6,
        color=(0.98, 0.99, 1.0),
    )
    # Crisp cool rim light separating chassis from dark navy studio
    add_area_light(
        scene,
        name="RimLight",
        location=(2.6, 2.8, 2.2),
        target=target,
        energy=220.0,
        size=3.0,
        size_y=0.9,
        color=(0.75, 0.86, 1.0),
    )
    # Subtle top overhead reflection card light
    add_area_light(
        scene,
        name="TopFillLight",
        location=(0.0, -0.4, 3.6),
        target=target,
        energy=55.0,
        size=2.4,
        size_y=1.4,
        color=(0.92, 0.95, 1.0),
    )


def create_frame_counter_node_group() -> bpy.types.NodeTree:
    """Create a Geometry Nodes group that turns Scene Frame into 3D filled text.

    Works under `--factory-startup` with zero Python autoexec/drivers.
    """
    mat_hud = make_emission_material(
        "FrameHUD_White",
        color=(1.0, 1.0, 1.0, 1.0),
        strength=4.5,
    )

    ng = bpy.data.node_groups.new("ShotReview_FrameCounter_GN", "GeometryNodeTree")
    ng.interface.new_socket(
        name="Geometry",
        in_out="OUTPUT",
        socket_type="NodeSocketGeometry",
    )

    nodes = ng.nodes
    links = ng.links

    scene_time = nodes.new("GeometryNodeInputSceneTime")
    scene_time.location = (-600, 0)

    val_to_str = nodes.new("FunctionNodeValueToString")
    val_to_str.location = (-400, 0)
    if "Decimals" in val_to_str.inputs:
        val_to_str.inputs["Decimals"].default_value = 0

    str_to_curves = nodes.new("GeometryNodeStringToCurves")
    str_to_curves.location = (-180, 0)
    # Blender 5.2 turned Align X/Y into menu input sockets; older versions keep node properties.
    for prop, socket, value in (("align_x", "Align X", "LEFT"), ("align_y", "Align Y", "BOTTOM")):
        if hasattr(str_to_curves, prop):
            setattr(str_to_curves, prop, value)
        elif socket in str_to_curves.inputs:
            str_to_curves.inputs[socket].default_value = value.title()  # menu items are "Left", "Bottom"
    if "Size" in str_to_curves.inputs:
        str_to_curves.inputs["Size"].default_value = 0.055

    realize = nodes.new("GeometryNodeRealizeInstances")
    realize.location = (60, 0)

    fill_curve = nodes.new("GeometryNodeFillCurve")
    fill_curve.location = (260, 0)
    if hasattr(fill_curve, "mode"):
        fill_curve.mode = "NGONS"
    elif "Mode" in fill_curve.inputs:  # Blender 5.2: menu input socket
        fill_curve.inputs["Mode"].default_value = "N-gons"

    set_mat = nodes.new("GeometryNodeSetMaterial")
    set_mat.location = (460, 0)
    if "Material" in set_mat.inputs:
        set_mat.inputs["Material"].default_value = mat_hud

    group_out = nodes.new("NodeGroupOutput")
    group_out.location = (680, 0)

    links.new(scene_time.outputs["Frame"], val_to_str.inputs["Value"])
    links.new(val_to_str.outputs["String"], str_to_curves.inputs["String"])
    links.new(str_to_curves.outputs["Curve Instances"], realize.inputs["Geometry"])
    links.new(realize.outputs["Geometry"], fill_curve.inputs["Curve"])
    links.new(fill_curve.outputs["Mesh"], set_mat.inputs["Geometry"])
    links.new(set_mat.outputs["Geometry"], group_out.inputs["Geometry"])

    return ng


def attach_frame_hud(
    scene: bpy.types.Scene,
    cam_obj: bpy.types.Object,
    gn_tree: bpy.types.NodeTree,
    mat_backdrop: bpy.types.Material,
    shot_name: str,
) -> bpy.types.Object:
    mesh = bpy.data.meshes.new(f"FrameHUD_{shot_name}_Mesh")
    hud_obj = bpy.data.objects.new(f"FrameHUD_{shot_name}", mesh)
    scene.collection.objects.link(hud_obj)

    mod = hud_obj.modifiers.new(name="FrameCounter", type="NODES")
    mod.node_group = gn_tree

    hud_obj.parent = cam_obj
    # Camera looks down -Z; +X is right, +Y is up.
    # For a 50 mm lens on 36 mm sensor (16:9), at z = -1.0:
    # half-width = 0.36, half-height = 0.2025 -> bottom-left corner safe area:
    hud_obj.location = (-0.305, -0.165, -1.0)
    hud_obj.rotation_euler = (0.0, 0.0, 0.0)
    hud_obj.visible_shadow = False

    # Small dark matte pill behind the frame number so it stays crisp
    bpy.ops.mesh.primitive_plane_add(size=1.0, location=(0.0, 0.0, 0.0))
    bg = bpy.context.active_object
    bg.name = f"FrameHUD_BG_{shot_name}"
    bg.scale = (0.145, 0.072, 1.0)
    bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
    bg.data.materials.append(mat_backdrop)
    bg.parent = cam_obj
    bg.location = (-0.250, -0.140, -1.005)
    bg.rotation_euler = (0.0, 0.0, 0.0)
    bg.visible_shadow = False

    return hud_obj


def add_camera_with_motion(
    scene: bpy.types.Scene,
    name: str,
    target: bpy.types.Object,
    lens: float,
    keyframes: list[tuple[int, tuple[float, float, float]]],
) -> bpy.types.Object:
    cam_data = bpy.data.cameras.new(name=name)
    cam_data.lens = lens
    cam_data.sensor_width = 36.0
    cam_data.clip_start = 0.05
    cam_data.clip_end = 100.0

    cam_obj = bpy.data.objects.new(name=name, object_data=cam_data)
    scene.collection.objects.link(cam_obj)

    track = cam_obj.constraints.new(type="TRACK_TO")
    track.target = target
    track.track_axis = "TRACK_NEGATIVE_Z"
    track.up_axis = "UP_Y"

    for frame, loc in keyframes:
        cam_obj.location = loc
        cam_obj.keyframe_insert(data_path="location", frame=frame)

    # Smooth bezier handles for continuous cinematic motion
    if cam_obj.animation_data and cam_obj.animation_data.action:
        action = cam_obj.animation_data.action
        fcurves = getattr(action, "fcurves", None)
        if fcurves is not None:
            for fc in fcurves:
                for kp in fc.keyframe_points:
                    kp.interpolation = "BEZIER"
                    kp.handle_left_type = "AUTO_CLAMPED"
                    kp.handle_right_type = "AUTO_CLAMPED"

    return cam_obj


def build_cameras_and_markers(
    scene: bpy.types.Scene,
    target: bpy.types.Object,
) -> list[bpy.types.Object]:
    gn_tree = create_frame_counter_node_group()
    mat_backdrop = make_emission_material(
        "FrameHUD_Backdrop",
        color=hex_to_linear_rgba("#04060A"),
        strength=0.15,
    )

    # sh010 (frames 1-48): Smooth hero push-in
    cam_10 = add_camera_with_motion(
        scene,
        name="Cam_sh010",
        target=target,
        lens=50.0,
        keyframes=[
            (1, (-1.85, -3.55, 1.35)),
            (48, (-1.35, -2.55, 1.05)),
        ],
    )

    # sh020 (frames 49-96): Smooth orbital arc around the product
    arc_radius = 2.85
    arc_keys: list[tuple[int, tuple[float, float, float]]] = []
    for frame, deg in ((49, -115.0), (72, -75.0), (96, -35.0)):
        rad = math.radians(deg)
        x = arc_radius * math.cos(rad)
        y = arc_radius * math.sin(rad)
        z = 1.15 + 0.15 * math.sin(rad)
        arc_keys.append((frame, (x, y, z)))
    cam_20 = add_camera_with_motion(
        scene,
        name="Cam_sh020",
        target=target,
        lens=50.0,
        keyframes=arc_keys,
    )

    # sh030 (frames 97-144): Low macro slide across the emissive strip & cylinder
    cam_30 = add_camera_with_motion(
        scene,
        name="Cam_sh030",
        target=target,
        lens=50.0,
        keyframes=[
            (97, (-1.15, -2.15, 0.72)),
            (144, (1.10, -2.05, 0.88)),
        ],
    )

    shots = [
        ("sh010", 1, cam_10),
        ("sh020", 49, cam_20),
        ("sh030", 97, cam_30),
    ]

    for shot_name, start_frame, cam in shots:
        attach_frame_hud(scene, cam, gn_tree, mat_backdrop, shot_name)
        marker = scene.timeline_markers.new(name=shot_name, frame=start_frame)
        marker.camera = cam

    scene.camera = cam_10
    return [cam_10, cam_20, cam_30]


def verify_frame_hud(scene: bpy.types.Scene) -> None:
    """Verify the Geometry Nodes frame HUD updates geometry across frames 1, 49, 97."""
    counts = {}
    for frame in (1, 49, 97):
        scene.frame_set(frame)
        depsgraph = bpy.context.evaluated_depsgraph_get()
        hud = bpy.data.objects.get("FrameHUD_sh010")
        eval_obj = hud.evaluated_get(depsgraph)
        mesh = eval_obj.to_mesh()
        counts[frame] = len(mesh.vertices)
        eval_obj.to_mesh_clear()
    print(f"[make_test_film] FrameHUD evaluated vertex counts: {counts}")
    if len(set(counts.values())) < 2 or any(v == 0 for v in counts.values()):
        raise RuntimeError(f"FrameHUD did not update across frames: {counts}")


def main() -> None:
    repo_root = Path(__file__).resolve().parent.parent
    out_path = repo_root / "TestFilm" / "TestFilm.blend"

    # Optional custom output path after `--`
    if "--" in sys.argv:
        extra = sys.argv[sys.argv.index("--") + 1 :]
        if extra:
            out_path = Path(extra[0]).resolve()

    out_path.parent.mkdir(parents=True, exist_ok=True)

    clear_scene()
    scene = bpy.context.scene
    scene.name = "Scene"

    setup_world(scene)
    setup_render_and_color(scene)
    target = build_product_standin(scene)
    setup_lights(scene, target)
    build_cameras_and_markers(scene, target)

    verify_frame_hud(scene)

    scene.frame_set(1)
    bpy.ops.wm.save_as_mainfile(filepath=str(out_path))
    print(f"[make_test_film] Saved {out_path} ({scene.render.resolution_x}x{scene.render.resolution_y} @ {scene.render.fps}/{scene.render.fps_base})")


if __name__ == "__main__":
    main()
