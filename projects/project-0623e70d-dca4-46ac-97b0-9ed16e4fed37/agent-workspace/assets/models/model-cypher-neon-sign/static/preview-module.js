const THREE = require('three');

// ---------------------------------------------------------------------------
// CYPHER 发光霓虹灯牌（舞台后墙吊挂招牌）
// 坐标约定：+Y 向上，+Z 为正面（观众在南侧 +Z 面向北看舞台），模型锚点在几何中心。
// 整体外形：X 6.0m × Y 1.5m × Z 0.25m（外框与背板占满外形，吊耳在顶部内侧范围内）。
// 构造层次（由后到前）：金属背板 → 外框方管 → 内凹黑色衬板 → 霓虹管字母 → 前置内压条。
// ---------------------------------------------------------------------------

const ASSET_BRIEF = {
  identity: 'CYPHER 发光霓虹灯牌，地下仓库舞台后墙吊挂招牌',
  orientation: '+Y 向上，+Z 为正面（观众方向），模型锚点在包围盒中心',
  silhouette:
    '横向长条招牌：6.0m × 1.5m × 0.25m，深色金属外框包住内凹黑色衬板，洋红霓虹管字母横向居中，顶部两处金属吊耳',
  parts: [
    {
      name: 'SignFrame',
      role: '承重外框与安装基体',
      shape: '深色钢质外框方管（上/下/左/右四根）+ 背板 + 前侧内压条（亮钢）',
      material: 'frameSteel / frameTrim',
    },
    {
      name: 'RecessPanel',
      role: '霓虹管背景，压暗背景提升发光对比',
      shape: '内凹衬板，带分块接缝与四周压暗、轻微洋红溢光',
      material: 'recessPanel',
    },
    {
      name: 'NeonLetters',
      role: '招牌身份信息',
      shape: '沿大字笔画路径生成的圆截面霓虹管，六个字母 CYPHER 横向居中',
      material: 'neonMagenta',
    },
    {
      name: 'NeonAccent',
      role: '少量青色辅色，补足霓虹色层次',
      shape: '字母下方的青色细灯管下划线，两端各一段短竖头',
      material: 'neonCyan',
    },
    {
      name: 'TubeClips',
      role: '灯管支撑',
      shape: '从衬板伸出的小金属夹柱，托住灯管背面',
      material: 'clipSteel',
    },
    {
      name: 'Hangers',
      role: '吊挂安装件',
      shape: '背板上部两块带穿孔的钢制吊耳板，高出框顶，表示从天花板或墙面吊挂',
      material: 'frameTrim',
    },
    {
      name: 'FrameBolts',
      role: '框体装配细节',
      shape: '外框正面的小沉头螺栓',
      material: 'boltSteel',
    },
  ],
  materials: [
    'frameSteel（深色钢，金属度 0.9）',
    'frameTrim（亮钢压条与吊耳）',
    'recessPanel（近黑衬板，微洋红自发光）',
    'neonMagenta（洋红霓虹管，高 emissive）',
    'neonCyan（青色霓虹管，高 emissive）',
    'clipSteel（暗钢夹柱）',
    'boltSteel（亮钢螺栓）',
  ],
  connections: [
    '外框方管与背板四边贴合，形成内凹腔体',
    '衬板贴在外框内侧壁之间，前沿低于外框前沿，形成 0.18m 凹腔',
    '灯管由夹柱从衬板伸出托住，全部位于外框前沿之后',
    '吊耳板下部嵌入背板，顶部穿孔高出框顶 0.04m',
  ],
  requiredDetails: [
    '圆截面灯管（非扁平贴片）',
    '字母 CYPHER 横向居中',
    '内凹衬板造成的前后层次',
    '两处金属吊耳',
    '少量青色辅色灯管',
  ],
};

// ---------------------------------------------------------------------------
// 尺寸常量（单位 m，模型局部坐标）
// ---------------------------------------------------------------------------
const DIMS = {
  halfWidth: 3.0,
  halfHeight: 0.71, // 外框半高：框体 1.42，顶部吊耳补足到 1.50
  backZ: -0.125,
  plateBackZ: -0.112,
  plateFrontZ: -0.085,
  recessFrontZ: -0.055,
  frameFrontZ: 0.125,
  frameBar: 0.08,
  lipInset: 0.04,
  lipCenterZ: 0.095,
  lipDepth: 0.02,
  tubeZ: 0.035,
  tubeRadius: 0.038,
  accentRadius: 0.03,
  letterScale: 0.94,
  letterCenterY: 0.01,
  letterPitch: 0.856,
  accentY: -0.51,
  hangerBottom: 0.55,
  hangerTopCenter: 0.665,
  hangerHalfWidth: 0.085,
  hangerHoleY: 0.7,
  hangerHoleR: 0.026,
  hangerThickness: 0.021,
  // 框体在包围盒内下移，顶部让出 0.08 给吊耳，保证整体高 1.50m 且锚点位于中心
  offsetY: -0.04,
};

const LETTER_SEQUENCE = ['C', 'Y', 'P', 'H', 'E', 'R'];

// 单线字母笔画：折线（二维 x,y，原点为字母中心），转角圆角由 roundCorners 生成。
const LETTER_GLYPHS = {
  C: [{ arc: { cx: 0, cy: 0, rx: 0.3, ry: 0.41, from: 52, to: 308 } }],
  Y: [
    { points: [[-0.31, 0.41], [0, 0.03], [0.31, 0.41]], radius: 0.045 },
    { points: [[0, 0.02], [0, -0.41]] },
  ],
  P: [{ points: [[-0.26, -0.41], [-0.26, 0.41], [0.06, 0.41], [0.06, 0.1], [-0.26, 0.1]], radius: 0.05 }],
  H: [
    { points: [[-0.28, -0.41], [-0.28, 0.41]] },
    { points: [[0.28, -0.41], [0.28, 0.41]] },
    { points: [[-0.29, 0.02], [0.29, 0.02]] },
  ],
  E: [
    { points: [[0.24, -0.41], [-0.24, -0.41], [-0.24, 0.41], [0.24, 0.41]], radius: 0.05 },
    { points: [[-0.24, 0.02], [0.16, 0.02]] },
  ],
  R: [
    { points: [[-0.26, -0.41], [-0.26, 0.41], [0.06, 0.41], [0.06, 0.1], [-0.26, 0.1]], radius: 0.05 },
    { points: [[0.02, 0.085], [0.3, -0.41]] },
  ],
};

// ---------------------------------------------------------------------------
// 通用工具
// ---------------------------------------------------------------------------
function makeCanvas(width, height) {
  const canvas = document.createElement('canvas');
  canvas.width = width;
  canvas.height = height;
  const ctx = canvas.getContext('2d');
  if (!ctx) throw new Error('Canvas 2D context is required');
  return { canvas, ctx };
}

function makeRng(seed) {
  let state = seed >>> 0;
  return function next() {
    state = (state * 1664525 + 1013904223) >>> 0;
    return state / 4294967296;
  };
}

function clamp(value, min, max) {
  return Math.min(max, Math.max(min, value));
}

// 按真实尺寸重算 BoxGeometry 六面 UV，使细长构件的贴图密度一致。
function scaleBoxUv(geometry, size, tile) {
  if (!tile) return;
  const uv = geometry.attributes.uv;
  const width = size[0];
  const height = size[1];
  const depth = size[2];
  const faceScales = [
    [depth / tile, height / tile],
    [depth / tile, height / tile],
    [width / tile, depth / tile],
    [width / tile, depth / tile],
    [width / tile, height / tile],
    [width / tile, height / tile],
  ];
  for (let face = 0; face < 6; face += 1) {
    const scaleU = faceScales[face][0];
    const scaleV = faceScales[face][1];
    for (let corner = 0; corner < 4; corner += 1) {
      const index = face * 4 + corner;
      uv.setXY(index, uv.getX(index) * scaleU, uv.getY(index) * scaleV);
    }
  }
  uv.needsUpdate = true;
}

function addBox(parent, name, size, position, material, tile) {
  const safeSize = [Math.abs(size[0]), Math.abs(size[1]), Math.abs(size[2])];
  const geometry = new THREE.BoxGeometry(safeSize[0], safeSize[1], safeSize[2]);
  if (tile) scaleBoxUv(geometry, safeSize, tile);
  const mesh = new THREE.Mesh(geometry, material);
  mesh.name = name;
  mesh.position.set(position[0], position[1], position[2]);
  mesh.castShadow = true;
  mesh.receiveShadow = true;
  parent.add(mesh);
  return mesh;
}

function addCylinder(parent, name, radius, height, segments, position, material, axis) {
  const geometry = new THREE.CylinderGeometry(radius, radius, height, segments, 1, false);
  const mesh = new THREE.Mesh(geometry, material);
  mesh.name = name;
  mesh.position.set(position[0], position[1], position[2]);
  if (axis === 'z') mesh.rotation.x = Math.PI / 2;
  if (axis === 'x') mesh.rotation.z = Math.PI / 2;
  mesh.castShadow = true;
  mesh.receiveShadow = true;
  parent.add(mesh);
  return mesh;
}

// ---------------------------------------------------------------------------
// 程序化贴图
// ---------------------------------------------------------------------------
function createBrushedRoughness() {
  const { canvas, ctx } = makeCanvas(256, 64);
  const rng = makeRng(20240612);
  ctx.fillStyle = '#b4b4b4';
  ctx.fillRect(0, 0, 256, 64);

  for (let i = 0; i < 220; i += 1) {
    const y = rng() * 64;
    const length = 30 + rng() * 200;
    const x = rng() * 256;
    const shade = Math.round(205 + rng() * 30);
    ctx.strokeStyle = `rgba(${shade},${shade},${shade},0.12)`;
    ctx.lineWidth = 0.6 + rng() * 1.2;
    ctx.beginPath();
    ctx.moveTo(x, y);
    ctx.lineTo(x + length, y + (rng() - 0.5) * 0.8);
    ctx.stroke();
  }

  for (let i = 0; i < 60; i += 1) {
    const x = rng() * 256;
    const y = rng() * 64;
    const radius = 4 + rng() * 14;
    const shade = Math.round(190 + rng() * 30);
    const gradient = ctx.createRadialGradient(x, y, 0, x, y, radius);
    gradient.addColorStop(0, `rgba(${shade},${shade},${shade},0.12)`);
    gradient.addColorStop(1, 'rgba(180,180,180,0)');
    ctx.fillStyle = gradient;
    ctx.fillRect(x - radius, y - radius, radius * 2, radius * 2);
  }

  const texture = new THREE.CanvasTexture(canvas);
  texture.colorSpace = THREE.NoColorSpace;
  texture.wrapS = THREE.RepeatWrapping;
  texture.wrapT = THREE.RepeatWrapping;
  texture.anisotropy = 4;
  texture.needsUpdate = true;
  return texture;
}

function createPanelTexture() {
  const { canvas, ctx } = makeCanvas(512, 128);
  const rng = makeRng(778899);

  const base = ctx.createLinearGradient(0, 0, 0, 128);
  base.addColorStop(0, '#15171b');
  base.addColorStop(0.45, '#0e1013');
  base.addColorStop(1, '#0a0b0e');
  ctx.fillStyle = base;
  ctx.fillRect(0, 0, 512, 128);

  for (let i = 0; i < 5200; i += 1) {
    const x = rng() * 512;
    const y = rng() * 128;
    const v = Math.round(24 + rng() * 34);
    ctx.fillStyle = `rgba(${v},${v + 2},${v + 6},0.5)`;
    ctx.fillRect(x, y, 1, 1);
  }

  [1 / 3, 2 / 3].forEach((ratio) => {
    const x = Math.round(512 * ratio);
    ctx.fillStyle = 'rgba(0,0,0,0.6)';
    ctx.fillRect(x, 0, 2, 128);
    ctx.fillStyle = 'rgba(120,132,145,0.12)';
    ctx.fillRect(x + 2, 0, 1, 128);
  });

  const vignette = ctx.createLinearGradient(0, 0, 0, 128);
  vignette.addColorStop(0, 'rgba(0,0,0,0.6)');
  vignette.addColorStop(0.2, 'rgba(0,0,0,0)');
  vignette.addColorStop(0.8, 'rgba(0,0,0,0)');
  vignette.addColorStop(1, 'rgba(0,0,0,0.65)');
  ctx.fillStyle = vignette;
  ctx.fillRect(0, 0, 512, 128);

  const texture = new THREE.CanvasTexture(canvas);
  texture.colorSpace = THREE.SRGBColorSpace;
  texture.wrapS = THREE.ClampToEdgeWrapping;
  texture.wrapT = THREE.ClampToEdgeWrapping;
  texture.anisotropy = 8;
  texture.needsUpdate = true;
  return texture;
}

// ---------------------------------------------------------------------------
// 材质表
// ---------------------------------------------------------------------------
function createMaterials(logger) {
  const brushed = createBrushedRoughness();
  const panelMap = createPanelTexture();

  const steel = (name, color, roughness, metalness, roughnessMap) => {
    const material = new THREE.MeshStandardMaterial({
      color,
      roughness,
      metalness,
      flatShading: true,
      roughnessMap: roughnessMap || null,
      side: THREE.FrontSide,
    });
    material.name = name;
    return material;
  };

  const neon = (name, color, emissive, intensity) => {
    const material = new THREE.MeshStandardMaterial({
      color,
      emissive,
      emissiveIntensity: intensity,
      roughness: 0.32,
      metalness: 0.0,
      side: THREE.FrontSide,
    });
    material.name = name;
    return material;
  };

  const recessPanel = new THREE.MeshStandardMaterial({
    color: 0xa8adb4,
    map: panelMap,
    roughness: 0.62,
    metalness: 0.34,
    emissive: 0x2a0812,
    emissiveIntensity: 0.4,
    flatShading: true,
    side: THREE.FrontSide,
  });
  recessPanel.name = 'recessPanel';

  if (logger) logger.info('Cypher neon sign materials prepared');

  return {
    frameSteel: steel('frameSteel', 0x343a40, 0.42, 0.9, brushed),
    backPlateSteel: steel('backPlateSteel', 0x2f353b, 0.56, 0.86, null),
    frameTrim: steel('frameTrim', 0x99a1a8, 0.3, 0.92, brushed),
    clipSteel: steel('clipSteel', 0x434a50, 0.5, 0.82, brushed),
    boltSteel: steel('boltSteel', 0x9da5ac, 0.28, 0.95, brushed),
    recessPanel,
    neonMagenta: neon('neonMagenta', 0xff77b4, 0xff2077, 2.4),
    neonCyan: neon('neonCyan', 0x9df7ff, 0x18d2ff, 2.0),
  };
}

// ---------------------------------------------------------------------------
// 笔画路径采样
// ---------------------------------------------------------------------------
function sampleEllipseArc(spec, step) {
  const { cx, cy, rx, ry, from, to } = spec;
  const a0 = (from * Math.PI) / 180;
  const a1 = (to * Math.PI) / 180;
  const sweep = Math.abs(a1 - a0);
  const circumference = Math.PI * (3 * (rx + ry) - Math.sqrt((3 * rx + ry) * (rx + 3 * ry)));
  const segments = Math.max(8, Math.ceil((circumference * (sweep / (Math.PI * 2))) / step));
  const points = [];
  for (let i = 0; i <= segments; i += 1) {
    const angle = a0 + (a1 - a0) * (i / segments);
    points.push({ x: cx + Math.cos(angle) * rx, y: cy + Math.sin(angle) * ry });
  }
  return points;
}

function roundCorners(points, radius, arcStep) {
  if (points.length < 3) return points.slice();
  const out = [points[0]];
  for (let i = 1; i < points.length - 1; i += 1) {
    const prev = points[i - 1];
    const corner = points[i];
    const next = points[i + 1];
    const d1x = prev.x - corner.x;
    const d1y = prev.y - corner.y;
    const d2x = next.x - corner.x;
    const d2y = next.y - corner.y;
    const l1 = Math.hypot(d1x, d1y);
    const l2 = Math.hypot(d2x, d2y);
    if (l1 < 1e-6 || l2 < 1e-6) continue;
    const u1x = d1x / l1;
    const u1y = d1y / l1;
    const u2x = d2x / l2;
    const u2y = d2y / l2;
    const dot = clamp(u1x * u2x + u1y * u2y, -1, 1);
    const beta = Math.acos(dot);
    if (beta > Math.PI - 1e-3) {
      out.push({ x: corner.x, y: corner.y });
      continue;
    }
    const trimLimit = Math.min(l1, l2) * 0.48;
    const trim = Math.min(radius, trimLimit);
    if (trim < 1e-4) {
      out.push({ x: corner.x, y: corner.y });
      continue;
    }
    const half = beta / 2;
    const filletRadius = trim * Math.tan(half);
    const bisLength = Math.hypot(u1x + u2x, u1y + u2y);
    if (bisLength < 1e-6) {
      out.push({ x: corner.x, y: corner.y });
      continue;
    }
    const bisX = (u1x + u2x) / bisLength;
    const bisY = (u1y + u2y) / bisLength;
    const centerDistance = filletRadius / Math.max(1e-5, Math.sin(half));
    const centerX = corner.x + bisX * centerDistance;
    const centerY = corner.y + bisY * centerDistance;
    const startX = corner.x + u1x * trim;
    const startY = corner.y + u1y * trim;
    const endX = corner.x + u2x * trim;
    const endY = corner.y + u2y * trim;
    const angleStart = Math.atan2(startY - centerY, startX - centerX);
    const angleEnd = Math.atan2(endY - centerY, endX - centerX);
    let delta = angleEnd - angleStart;
    while (delta > Math.PI) delta -= Math.PI * 2;
    while (delta < -Math.PI) delta += Math.PI * 2;
    const steps = Math.max(2, Math.ceil((Math.abs(delta) * filletRadius) / arcStep));
    for (let s = 0; s <= steps; s += 1) {
      const angle = angleStart + delta * (s / steps);
      out.push({
        x: centerX + Math.cos(angle) * filletRadius,
        y: centerY + Math.sin(angle) * filletRadius,
      });
    }
  }
  out.push(points[points.length - 1]);
  return out;
}

function resamplePolyline(points, spacing) {
  if (points.length < 2) return points.slice();
  const out = [points[0]];
  for (let i = 1; i < points.length; i += 1) {
    const a = points[i - 1];
    const b = points[i];
    const distance = Math.hypot(b.x - a.x, b.y - a.y);
    if (distance < 1e-9) continue;
    const steps = Math.max(1, Math.ceil(distance / spacing));
    for (let s = 1; s <= steps; s += 1) {
      const k = s / steps;
      out.push({ x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k });
    }
  }
  return out;
}

// ---------------------------------------------------------------------------
// 圆截面灯管几何
// ---------------------------------------------------------------------------
function triangleNormal(positions, a, b, c) {
  const ax = positions[a * 3];
  const ay = positions[a * 3 + 1];
  const az = positions[a * 3 + 2];
  const e1x = positions[b * 3] - ax;
  const e1y = positions[b * 3 + 1] - ay;
  const e1z = positions[b * 3 + 2] - az;
  const e2x = positions[c * 3] - ax;
  const e2y = positions[c * 3 + 1] - ay;
  const e2z = positions[c * 3 + 2] - az;
  return new THREE.Vector3(
    e1y * e2z - e1z * e2y,
    e1z * e2x - e1x * e2z,
    e1x * e2y - e1y * e2x,
  );
}

function createTubeGeometry(points, radius, radialSegments) {
  const path = [];
  for (let i = 0; i < points.length; i += 1) {
    const p = points[i];
    if (!Number.isFinite(p.x) || !Number.isFinite(p.y) || !Number.isFinite(p.z)) continue;
    if (path.length > 0 && path[path.length - 1].distanceToSquared(p) < 1e-10) continue;
    path.push(p.clone());
  }
  if (path.length < 2) return null;

  const count = path.length;
  const rings = Math.max(5, radialSegments);

  const tangents = [];
  for (let i = 0; i < count; i += 1) {
    let tangent;
    if (i === 0) tangent = path[1].clone().sub(path[0]);
    else if (i === count - 1) tangent = path[i].clone().sub(path[i - 1]);
    else tangent = path[i + 1].clone().sub(path[i - 1]);
    if (tangent.lengthSq() < 1e-14) tangent.set(0, 0, 1);
    tangents.push(tangent.normalize());
  }

  // 平行移动法向，避免直管段出现扭转
  const frameNormals = [];
  const reference = Math.abs(tangents[0].z) < 0.9 ? new THREE.Vector3(0, 0, 1) : new THREE.Vector3(0, 1, 0);
  let normal = new THREE.Vector3().crossVectors(tangents[0], reference);
  if (normal.lengthSq() < 1e-12) normal.set(1, 0, 0);
  normal.normalize();
  frameNormals.push(normal.clone());

  for (let i = 1; i < count; i += 1) {
    const prevTangent = tangents[i - 1];
    const currentTangent = tangents[i];
    const axis = new THREE.Vector3().crossVectors(prevTangent, currentTangent);
    const sinAngle = axis.length();
    const cosAngle = clamp(prevTangent.dot(currentTangent), -1, 1);
    if (sinAngle > 1e-9) {
      const quaternion = new THREE.Quaternion().setFromAxisAngle(
        axis.multiplyScalar(1 / sinAngle),
        Math.atan2(sinAngle, cosAngle),
      );
      normal = normal.clone().applyQuaternion(quaternion);
    }
    normal = normal.clone().sub(currentTangent.clone().multiplyScalar(normal.dot(currentTangent)));
    if (normal.lengthSq() < 1e-12) {
      normal = new THREE.Vector3().crossVectors(currentTangent, reference);
      if (normal.lengthSq() < 1e-12) normal.set(1, 0, 0);
    }
    normal.normalize();
    frameNormals.push(normal.clone());
  }

  const positions = [];
  const uvs = [];
  for (let i = 0; i < count; i += 1) {
    const tangent = tangents[i];
    const n = frameNormals[i];
    const binormal = new THREE.Vector3().crossVectors(tangent, n).normalize();
    for (let k = 0; k < rings; k += 1) {
      const angle = (k / rings) * Math.PI * 2;
      const cos = Math.cos(angle);
      const sin = Math.sin(angle);
      positions.push(
        path[i].x + (n.x * cos + binormal.x * sin) * radius,
        path[i].y + (n.y * cos + binormal.y * sin) * radius,
        path[i].z + (n.z * cos + binormal.z * sin) * radius,
      );
      uvs.push(i / (count - 1), k / rings);
    }
  }

  const indices = [];
  for (let i = 0; i < count - 1; i += 1) {
    for (let k = 0; k < rings; k += 1) {
      const kNext = (k + 1) % rings;
      const a = i * rings + k;
      const b = i * rings + kNext;
      const c = (i + 1) * rings + k;
      const d = (i + 1) * rings + kNext;
      indices.push(a, c, d, a, d, b);
    }
  }

  // 侧壁绕序校正：与首圈径向比较
  const sideNormal = triangleNormal(positions, indices[0], indices[1], indices[2]);
  const radial = new THREE.Vector3(
    positions[indices[0] * 3] - path[0].x,
    positions[indices[0] * 3 + 1] - path[0].y,
    positions[indices[0] * 3 + 2] - path[0].z,
  );
  if (sideNormal.dot(radial) < 0) {
    for (let i = 0; i < indices.length; i += 3) {
      const tmp = indices[i + 1];
      indices[i + 1] = indices[i + 2];
      indices[i + 2] = tmp;
    }
  }

  // 端面封盖：独立顶点保证硬边，用法向与切线方向校验绕序
  const appendCap = (ringIndex, centerPoint, outward) => {
    const base = positions.length / 3;
    positions.push(centerPoint.x, centerPoint.y, centerPoint.z);
    uvs.push(0.5, 0.5);
    for (let k = 0; k < rings; k += 1) {
      const src = (ringIndex * rings + k) * 3;
      positions.push(positions[src], positions[src + 1], positions[src + 2]);
      uvs.push(
        0.5 + Math.cos((k / rings) * Math.PI * 2) * 0.5,
        0.5 + Math.sin((k / rings) * Math.PI * 2) * 0.5,
      );
    }
    const capIndices = [];
    for (let k = 0; k < rings; k += 1) {
      const kNext = (k + 1) % rings;
      capIndices.push(base, base + 1 + k, base + 1 + kNext);
    }
    const probeNormal = triangleNormal(positions, capIndices[0], capIndices[1], capIndices[2]);
    if (probeNormal.dot(outward) < 0) {
      for (let i = 0; i < capIndices.length; i += 3) {
        const tmp = capIndices[i + 1];
        capIndices[i + 1] = capIndices[i + 2];
        capIndices[i + 2] = tmp;
      }
    }
    for (let i = 0; i < capIndices.length; i += 1) indices.push(capIndices[i]);
  };

  appendCap(0, path[0], tangents[0].clone().multiplyScalar(-1));
  appendCap(count - 1, path[count - 1], tangents[count - 1].clone());

  const geometry = new THREE.BufferGeometry();
  geometry.setAttribute('position', new THREE.Float32BufferAttribute(positions, 3));
  geometry.setAttribute('uv', new THREE.Float32BufferAttribute(uvs, 2));
  geometry.setIndex(indices);
  geometry.computeVertexNormals();
  geometry.computeBoundingSphere();
  return geometry;
}

function createNeonStroke(parent, name, points2D, options) {
  const { spread, height, z, radius, material, cornerRadius, straightStep, arcStep, scale } = options;
  const factor = scale || 1;
  let planar = points2D
    .map((point) => ({ x: point[0] * factor, y: point[1] * factor }))
    .filter((point) => Number.isFinite(point.x) && Number.isFinite(point.y));
  if (planar.length < 2) return null;
  planar = roundCorners(planar, cornerRadius, arcStep);
  planar = resamplePolyline(planar, straightStep);

  const points3D = planar.map((point) => new THREE.Vector3(point.x + spread, point.y + height, z));
  const geometry = createTubeGeometry(points3D, radius, 10);
  if (!geometry) return null;

  const mesh = new THREE.Mesh(geometry, material);
  mesh.name = name;
  mesh.castShadow = false;
  mesh.receiveShadow = false;
  parent.add(mesh);
  return mesh;
}

// ---------------------------------------------------------------------------
// 部件构建
// ---------------------------------------------------------------------------
function buildFrame(root, mats) {
  const group = new THREE.Group();
  group.name = 'SignFrame';
  group.position.y = DIMS.offsetY;
  root.add(group);

  const { halfWidth, halfHeight, plateBackZ, plateFrontZ, frameFrontZ, frameBar, lipInset, lipCenterZ, lipDepth } = DIMS;

  addBox(
    group,
    'Frame_BackPlate',
    [halfWidth * 2, halfHeight * 2, plateFrontZ - plateBackZ],
    [0, 0, (plateBackZ + plateFrontZ) / 2],
    mats.backPlateSteel,
    0.6,
  );

  const barDepth = frameFrontZ - plateFrontZ;
  const barZ = (plateFrontZ + frameFrontZ) / 2;
  addBox(group, 'Frame_TopBar', [halfWidth * 2, frameBar, barDepth], [0, halfHeight - frameBar / 2, barZ], mats.frameSteel, 0.5);
  addBox(group, 'Frame_BottomBar', [halfWidth * 2, frameBar, barDepth], [0, -halfHeight + frameBar / 2, barZ], mats.frameSteel, 0.5);
  addBox(
    group,
    'Frame_LeftBar',
    [frameBar, halfHeight * 2 - frameBar * 2, barDepth],
    [-halfWidth + frameBar / 2, 0, barZ],
    mats.frameSteel,
    0.5,
  );
  addBox(
    group,
    'Frame_RightBar',
    [frameBar, halfHeight * 2 - frameBar * 2, barDepth],
    [halfWidth - frameBar / 2, 0, barZ],
    mats.frameSteel,
    0.5,
  );

  // 内压条：贴在开口内沿并向前探出，形成「外框—压条—凹腔」三层读法
  const innerWidth = halfWidth * 2 - frameBar * 2;
  const innerHeight = halfHeight * 2 - frameBar * 2;
  addBox(group, 'Frame_LipTop', [innerWidth, lipInset, lipDepth], [0, innerHeight / 2 - lipInset / 2, lipCenterZ], mats.frameTrim, 0.4);
  addBox(group, 'Frame_LipBottom', [innerWidth, lipInset, lipDepth], [0, -innerHeight / 2 + lipInset / 2, lipCenterZ], mats.frameTrim, 0.4);
  addBox(group, 'Frame_LipLeft', [lipInset, innerHeight - lipInset * 2, lipDepth], [-innerWidth / 2 + lipInset / 2, 0, lipCenterZ], mats.frameTrim, 0.4);
  addBox(group, 'Frame_LipRight', [lipInset, innerHeight - lipInset * 2, lipDepth], [innerWidth / 2 - lipInset / 2, 0, lipCenterZ], mats.frameTrim, 0.4);

  // 外框正面螺栓
  const boltZ = frameFrontZ - 0.008;
  const boltSpots = [
    [-halfWidth + frameBar / 2, halfHeight - 0.42],
    [-halfWidth + frameBar / 2, -halfHeight + 0.42],
    [halfWidth - frameBar / 2, halfHeight - 0.42],
    [halfWidth - frameBar / 2, -halfHeight + 0.42],
    [-2.2, halfHeight - frameBar / 2],
    [2.2, halfHeight - frameBar / 2],
    [-2.2, -halfHeight + frameBar / 2],
    [2.2, -halfHeight + frameBar / 2],
  ];
  boltSpots.forEach((spot, index) => {
    addCylinder(group, `Frame_Bolt_${index + 1}`, 0.017, 0.012, 8, [spot[0], spot[1], boltZ], mats.boltSteel, 'z');
  });

  return group;
}

function buildRecessPanel(root, mats) {
  const { plateFrontZ, recessFrontZ, frameBar } = DIMS;
  const innerWidth = DIMS.halfWidth * 2 - frameBar * 2;
  const innerHeight = DIMS.halfHeight * 2 - frameBar * 2;

  const group = new THREE.Group();
  group.name = 'RecessPanel';
  group.position.y = DIMS.offsetY;
  root.add(group);

  // 衬板后端嵌入背板 4mm，避免共面 z-fighting
  const panelBackZ = plateFrontZ - 0.004;
  addBox(
    group,
    'Recess_BackPanel',
    [innerWidth, innerHeight, panelBackZ - recessFrontZ],
    [0, 0, (panelBackZ + recessFrontZ) / 2],
    mats.recessPanel,
    0,
  );
  return group;
}

function buildLetters(root, mats) {
  const group = new THREE.Group();
  group.name = 'NeonLetters';
  group.position.y = DIMS.offsetY;
  root.add(group);

  const firstX = -((LETTER_SEQUENCE.length - 1) * DIMS.letterPitch) / 2;
  const clipAnchors = [];

  LETTER_SEQUENCE.forEach((letter, index) => {
    const centerX = firstX + index * DIMS.letterPitch;
    const strokes = LETTER_GLYPHS[letter] || [];
    strokes.forEach((stroke, strokeIndex) => {
      const points2D = stroke.arc
        ? sampleEllipseArc(stroke.arc, 0.05).map((point) => [point.x, point.y])
        : stroke.points;
      const suffix = strokes.length > 1 ? `_${strokeIndex + 1}` : '';
      createNeonStroke(group, `Letter_${letter}${suffix}`, points2D, {
        spread: centerX,
        height: DIMS.letterCenterY,
        z: DIMS.tubeZ,
        radius: DIMS.tubeRadius,
        material: mats.neonMagenta,
        cornerRadius: (stroke.radius || 0.05) * DIMS.letterScale,
        straightStep: 0.11,
        arcStep: 0.045,
        scale: DIMS.letterScale,
      });
    });
    clipAnchors.push([centerX, DIMS.letterCenterY]);
  });

  return { group, clipAnchors };
}

function buildAccent(root, mats) {
  const group = new THREE.Group();
  group.name = 'NeonAccent';
  group.position.y = DIMS.offsetY;
  root.add(group);

  const accentHalfWidth = 2.14;
  const strokeOptions = {
    spread: 0,
    height: 0,
    z: DIMS.tubeZ,
    radius: DIMS.accentRadius,
    material: mats.neonCyan,
    cornerRadius: 0.03,
    straightStep: 0.12,
    arcStep: 0.05,
  };
  createNeonStroke(group, 'Accent_Underline', [[-accentHalfWidth, DIMS.accentY], [accentHalfWidth, DIMS.accentY]], strokeOptions);
  createNeonStroke(group, 'Accent_TickLeft', [[-accentHalfWidth, DIMS.accentY], [-accentHalfWidth, -0.4]], strokeOptions);
  createNeonStroke(group, 'Accent_TickRight', [[accentHalfWidth, DIMS.accentY], [accentHalfWidth, -0.4]], strokeOptions);

  return group;
}

function buildTubeClips(root, mats, letterAnchors) {
  const group = new THREE.Group();
  group.name = 'TubeClips';
  group.position.y = DIMS.offsetY;
  root.add(group);

  const clipFrontZ = DIMS.tubeZ - DIMS.tubeRadius + 0.005;
  const clipBackZ = DIMS.recessFrontZ - 0.006;
  const clipLength = clipFrontZ - clipBackZ;
  const clipZ = (clipFrontZ + clipBackZ) / 2;
  const s = DIMS.letterScale;
  const specs = [
    { x: letterAnchors[0][0] - 0.3 * s, y: letterAnchors[0][1] },
    { x: letterAnchors[1][0], y: letterAnchors[1][1] - 0.18 * s },
    { x: letterAnchors[2][0] - 0.26 * s, y: letterAnchors[2][1] - 0.16 * s },
    { x: letterAnchors[3][0] - 0.28 * s, y: letterAnchors[3][1] - 0.16 * s },
    { x: letterAnchors[4][0] - 0.24 * s, y: letterAnchors[4][1] - 0.16 * s },
    { x: letterAnchors[5][0] - 0.26 * s, y: letterAnchors[5][1] - 0.16 * s },
    { x: -1.4, y: DIMS.accentY },
    { x: 0, y: DIMS.accentY },
    { x: 1.4, y: DIMS.accentY },
  ];

  specs.forEach((spec, index) => {
    addCylinder(group, `Clip_${index + 1}`, 0.011, clipLength, 6, [spec.x, spec.y, clipZ], mats.clipSteel, 'z');
  });

  return group;
}

function createHangerTabGeometry() {
  const { hangerBottom, hangerTopCenter, hangerHalfWidth, hangerHoleY, hangerHoleR, hangerThickness } = DIMS;
  const shape = new THREE.Shape();
  // 逆时针轮廓，保证挤出后正面朝 +Z
  shape.moveTo(-hangerHalfWidth, hangerBottom);
  shape.lineTo(hangerHalfWidth, hangerBottom);
  shape.lineTo(hangerHalfWidth, hangerTopCenter);
  shape.absarc(0, hangerTopCenter, hangerHalfWidth, 0, Math.PI, false);
  shape.lineTo(-hangerHalfWidth, hangerBottom);
  shape.closePath();

  const hole = new THREE.Path();
  hole.absarc(0, hangerHoleY, hangerHoleR, 0, Math.PI * 2, true);
  shape.holes.push(hole);

  return new THREE.ExtrudeGeometry(shape, {
    depth: hangerThickness,
    steps: 1,
    bevelEnabled: false,
    curveSegments: 10,
  });
}

function buildHangers(root, mats) {
  const group = new THREE.Group();
  group.name = 'Hangers';
  root.add(group);

  const tabGeometry = createHangerTabGeometry();
  [-2.3, 2.3].forEach((x, index) => {
    const suffix = index === 0 ? 'Left' : 'Right';
    const tab = new THREE.Mesh(tabGeometry, mats.frameTrim);
    tab.name = `Hanger_${suffix}Tab`;
    tab.position.set(x, 0, DIMS.backZ);
    tab.castShadow = true;
    tab.receiveShadow = true;
    group.add(tab);
  });

  return group;
}

// ---------------------------------------------------------------------------
// 入口
// ---------------------------------------------------------------------------
module.exports = function previewModule(moduleRoot, runtime) {
  const { helpers, logger } = runtime;
  helpers.clearGroup(moduleRoot);

  const root = new THREE.Group();
  root.name = 'CypherNeonSign';
  root.userData.assetBrief = ASSET_BRIEF;
  moduleRoot.add(root);

  const mats = createMaterials(logger);

  buildFrame(root, mats);
  buildRecessPanel(root, mats);
  const letters = buildLetters(root, mats);
  buildAccent(root, mats);
  buildTubeClips(root, mats, letters.clipAnchors);
  buildHangers(root, mats);

  let triangles = 0;
  root.traverse((object) => {
    if (!object.isMesh) return;
    const geometry = object.geometry;
    if (geometry.index) triangles += geometry.index.count / 3;
    else if (geometry.attributes.position) triangles += geometry.attributes.position.count / 3;
  });

  logger.info(`Cypher neon sign built: ${triangles} triangles`);
};
