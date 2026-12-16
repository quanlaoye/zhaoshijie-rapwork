# -*- coding: utf-8 -*-
"""生成「演出现场舞台防撞金属护栏」GLB 模型。

规格：
  长度 X = 1.80m，高度 Y = 1.15m，底座深 Z = 0.90m
  正面朝 +Z，底部中心对齐 (0, 0, 0)，最低点 Y = 0
  圆管截面 10 段，三角面 < 8000，文件 < 3MB
"""

import os

import numpy as np
import trimesh
from trimesh.visual.material import PBRMaterial

OUT_DIR = os.path.dirname(os.path.abspath(__file__))
OUT_FILE = os.path.join(OUT_DIR, "stage-crowd-barrier.glb")

SECTIONS = 10          # 圆管截面段数
LENGTH = 1.80          # X
HEIGHT = 1.15          # Y
DEPTH = 0.90           # Z

HALF_X = LENGTH / 2.0          # 0.900
HALF_Z = DEPTH / 2.0           # 0.450

RAIL_R = 0.023                 # 顶部扶手半径
POST_R = 0.022                 # 端部立柱半径
BAR_R = 0.011                  # 竖向格栅半径
MID_RAIL_R = 0.012             # 横向加强管半径
GROUND_TUBE_R = 0.020          # 底部连管半径

# 前挡板倾斜面：下缘 (y=0.06, z=0.405) -> 上缘 (y=1.11, z=0.10)
PANEL_Y0, PANEL_Z0 = 0.06, 0.405
PANEL_Y1, PANEL_Z1 = 1.11, 0.100
SLOPE = (PANEL_Z1 - PANEL_Z0) / (PANEL_Y1 - PANEL_Y0)


def z_at(y: float) -> float:
    """倾斜挡板在给定高度处的 Z 坐标。"""
    return PANEL_Z0 + SLOPE * (y - PANEL_Y0)


def tube(p0, p1, radius, sections=SECTIONS):
    """在两点之间生成圆柱管。"""
    p0 = np.asarray(p0, dtype=float)
    p1 = np.asarray(p1, dtype=float)
    vec = p1 - p0
    height = float(np.linalg.norm(vec))
    mesh = trimesh.creation.cylinder(radius=radius, height=height,
                                     sections=sections, cap=True)
    rot = trimesh.geometry.align_vectors([0.0, 0.0, 1.0], vec / height)
    rot[:3, 3] = (p0 + p1) / 2.0
    mesh.apply_transform(rot)
    return mesh


def bar(p0, p1, width, sections=SECTIONS):
    """在两点之间生成方钢（矩形截面柱）。"""
    p0 = np.asarray(p0, dtype=float)
    p1 = np.asarray(p1, dtype=float)
    vec = p1 - p0
    height = float(np.linalg.norm(vec))
    mesh = trimesh.creation.box(extents=[width, width, height])
    mesh.unmerge_vertices()
    rot = trimesh.geometry.align_vectors([0.0, 0.0, 1.0], vec / height)
    rot[:3, 3] = (p0 + p1) / 2.0
    mesh.apply_transform(rot)
    return mesh


def box(center, extents):
    mesh = trimesh.creation.box(extents=extents)
    mesh.apply_translation(center)
    # 拆分顶点，使方钢保持硬边（平面法线）
    mesh.unmerge_vertices()
    return mesh


def merge(meshes):
    return trimesh.util.concatenate(meshes)


# ---------------------------------------------------------------- 各部件建模
parts = {}

# 1. 顶部圆管扶手（沿 X 贯穿，多段圆管顶面校准到 y = 1.15）
handrail = tube(
    [-HALF_X, HEIGHT - RAIL_R, z_at(PANEL_Y1)],
    [HALF_X, HEIGHT - RAIL_R, z_at(PANEL_Y1)],
    RAIL_R,
)
handrail.apply_translation([0.0, HEIGHT - handrail.bounds[1][1], 0.0])
parts["顶部圆管扶手"] = handrail

# 2. 左右端部主立柱（决定总长 X = 1.80 的边界）
for side, sign, name in (("left", -1.0, "左侧端部主立柱"),
                         ("right", 1.0, "右侧端部主立柱")):
    x = sign * (HALF_X - POST_R)
    parts[name] = tube(
        [x, 0.015, z_at(0.015)],
        [x, HEIGHT - RAIL_R - 0.003, z_at(PANEL_Y1)],
        POST_R,
    )

# 3. 前挡板竖向格栅立柱（14 根，沿倾斜面均布）
bar_centers = np.linspace(-0.78, 0.78, 14)
grille = []
for x in bar_centers:
    grille.append(tube(
        [x, PANEL_Y0, PANEL_Z0 - 0.005],
        [x, PANEL_Y1, PANEL_Z1 - 0.008],
        BAR_R,
    ))
parts["前挡板竖向格栅立柱"] = merge(grille)

# 4. 前挡板横向加强管（三档，贴合倾斜面）
rails = []
for y in (0.30, 0.60, 0.90):
    rails.append(tube(
        [-0.86, y, z_at(y)],
        [0.86, y, z_at(y)],
        MID_RAIL_R,
    ))
parts["前挡板横向加强管"] = merge(rails)

# 5. 前侧底部横梁（挡板下沿，同时也是格栅落脚梁）
parts["前侧底部横梁"] = tube(
    [-0.86, 0.055, PANEL_Z0],
    [0.86, 0.055, PANEL_Z0],
    GROUND_TUBE_R,
)

# 6. 后侧横向落地连管
parts["后侧横向落地连管"] = tube(
    [-0.856, 0.055, -0.40],
    [0.856, 0.055, -0.40],
    GROUND_TUBE_R,
)

# 7. 左右三角斜撑（从后侧地面斜拉至立柱上部，构成三角稳定结构）
for sign, name in ((-1.0, "左侧三角斜撑"), (1.0, "右侧三角斜撑")):
    x = sign * 0.856
    parts[name] = bar(
        [x, 0.030, -0.40],
        [x, 1.090, z_at(1.090) + 0.005],
        0.050,
    )

# 8. 左右底座纵向支脚（落地扁钢，Z 向贯穿 0.90m，Y 底 = 0）
for sign, name in ((-1.0, "左侧底座纵向支脚"), (1.0, "右侧底座纵向支脚")):
    parts[name] = box(
        center=[sign * 0.856, 0.0125, 0.0],
        extents=[0.088, 0.025, DEPTH],
    )

# ---------------------------------------------------------------- 材质与场景
material = PBRMaterial(
    name="镀锌银灰金属",
    baseColorFactor=[0.780, 0.795, 0.812, 1.0],
    metallicFactor=1.0,
    roughnessFactor=0.34,
)

scene = trimesh.Scene()
for name, mesh in parts.items():
    mesh.visual = trimesh.visual.TextureVisuals(material=material)
    scene.add_geometry(mesh, geom_name=name, node_name=name)

# 归一化：X/Z 包围盒居中，最低点 Y = 0
bounds = scene.bounds
offset = np.array([
    -(bounds[0][0] + bounds[1][0]) / 2.0,
    -bounds[0][1],
    -(bounds[0][2] + bounds[1][2]) / 2.0,
])
scene.apply_translation(offset)

scene.export(OUT_FILE, include_normals=True)

# ---------------------------------------------------------------- 结果校验
check_scene = trimesh.load(OUT_FILE, process=False)
tri_count = int(sum(len(g.faces) for g in check_scene.geometry.values()))
bbox = check_scene.bounds
size = bbox[1] - bbox[0]
file_size = os.path.getsize(OUT_FILE)

print("=" * 62)
print("模型文件      :", OUT_FILE)
print("材质          : 镀锌银灰金属 (PBR metallic=1.0 / roughness=0.34)")
print("网格节点      :", "、".join(parts.keys()))
print("三角面数      : %d  (限制 8000)" % tri_count)
print("文件大小      : %.2f MB (%.0f bytes, 限制 3MB)"
      % (file_size / 1048576.0, file_size))
print("包围盒尺寸    : X=%.4f m, Y=%.4f m, Z=%.4f m"
      % (size[0], size[1], size[2]))
print("包围盒 XYZ 范围: min=(%.4f, %.4f, %.4f)  max=(%.4f, %.4f, %.4f)"
      % (bbox[0][0], bbox[0][1], bbox[0][2], bbox[1][0], bbox[1][1], bbox[1][2]))
print("最低点 Y      : %.6f" % bbox[0][1])
print("=" * 62)
print("检查: 面数 %s | 文件 %s | 尺寸 %s | 底部对齐 %s" % (
    "OK" if tri_count <= 8000 else "FAIL",
    "OK" if file_size < 3 * 1024 * 1024 else "FAIL",
    "OK" if (abs(size[0] - LENGTH) < 1e-4 and abs(size[1] - HEIGHT) < 1e-4
             and abs(size[2] - DEPTH) < 1e-4) else "FAIL",
    "OK" if abs(bbox[0][1]) < 1e-6 and abs((bbox[0][0] + bbox[1][0]) / 2) < 1e-4
    and abs((bbox[0][2] + bbox[1][2]) / 2) < 1e-4 else "FAIL",
))
