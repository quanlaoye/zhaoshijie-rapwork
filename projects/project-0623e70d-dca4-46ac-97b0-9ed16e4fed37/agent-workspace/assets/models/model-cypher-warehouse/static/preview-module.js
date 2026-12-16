const THREE = require('three');

// ---------------------------------------------------------------------------
// Cypher 现场仓库（可进入工业仓库）
// 室内净空间 X[-12,12] x Z[-16,16] x 净高 8.5（桁架下弦底面）。
// 北 = -Z，南 = +Z（主入口卷帘门），东 = +X，西 = -X，+Y 向上。
// 入口完成面（室内地坪顶面）局部 Y = 0，建筑主体中心在局部原点。
// ---------------------------------------------------------------------------

const ASSET_BRIEF = {
  identity: 'Cypher 现场仓库（可进入工业仓库，24m x 32m，净高 8.5m）',
  orientation:
    '北=-Z，南=+Z（主入口卷帘门），东=+X，西=-X，+Y 向上；入口完成面局部 Y=0，建筑主体中心在局部原点',
  parts: [
    'Shell/FloorSlab',
    'Shell/Walls',
    'Shell/RoofDeck',
    'Shell/Parapet',
    'Structure/Trusses',
    'Structure/Columns',
    'Stage/StageDeck',
    'Stage/StageSteps',
    'Stage/StageBackdrop',
    'Mezzanine/MezzanineDeck',
    'MezzanineGuardrail',
    'MezzanineStair',
    'RollerDoor',
    'FireDoor',
    'EntranceApron',
    'Details/PendantLights',
  ],
  materials: [
    'concreteFloor',
    'concreteWall',
    'corrugatedSteel',
    'roofDeck',
    'stageDeck',
    'steelDark',
    'steelMid',
    'steelGalv',
    'rollerSlat',
    'signCyan',
    'safetyPaint',
  ],
  connections: [
    '钢柱承桁架下弦，桁架端部落于东西墙内侧柱顶',
    '檩条承屋面板，屋面板底面 10.0',
    '夹层边梁与柱承楼板，楼板顶面 3.6',
    '钢梯上端与夹层楼面同标高 3.6，下端落地 0',
    '护栏立柱落于夹层楼板，楼梯口留缺口',
    '卷帘导轨贴洞口侧壁，帘鼓贴南墙内面',
  ],
  requiredDetails: [
    '真实门窗洞口',
    '舞台收边与可走台阶',
    '夹层护栏缺口与钢梯衔接',
    '卷帘鼓、底梁与导轨',
    '防火门框与独立门扇节点',
    '吊灯桁架与灯具（不含实际灯光）',
    '中央 8m 空地保持开敞',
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

function toTexture(canvas, colorSpace) {
  const texture = new THREE.CanvasTexture(canvas);
  texture.colorSpace = colorSpace;
  texture.wrapS = THREE.RepeatWrapping;
  texture.wrapT = THREE.RepeatWrapping;
  texture.anisotropy = 8;
  texture.needsUpdate = true;
  return texture;
}

// 按真实尺寸重算 BoxGeometry 六面 UV，使不同尺寸构件纹理密度一致。
function scaleBoxUv(geometry, size, tile) {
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

function addBox(parent, name, size, position, material, tile, rotation) {
  const geometry = new THREE.BoxGeometry(size[0], size[1], size[2]);
  if (tile) scaleBoxUv(geometry, size, tile);
  const mesh = new THREE.Mesh(geometry, material);
  mesh.name = name;
  mesh.position.set(position[0], position[1], position[2]);
  if (rotation) mesh.rotation.set(rotation[0], rotation[1], rotation[2]);
  mesh.castShadow = true;
  mesh.receiveShadow = true;
  parent.add(mesh);
  return mesh;
}

function addCylinder(parent, name, radiusTop, radiusBottom, height, segments, position, material, rotation, openEnded) {
  const geometry = new THREE.CylinderGeometry(radiusTop, radiusBottom, height, segments, 1, Boolean(openEnded));
  const mesh = new THREE.Mesh(geometry, material);
  mesh.name = name;
  mesh.position.set(position[0], position[1], position[2]);
  if (rotation) mesh.rotation.set(rotation[0], rotation[1], rotation[2]);
  mesh.castShadow = true;
  mesh.receiveShadow = true;
  parent.add(mesh);
  return mesh;
}

function addGroup(parent, name) {
  const group = new THREE.Group();
  group.name = name;
  parent.add(group);
  return group;
}

// ---------------------------------------------------------------------------
// 程序化贴图
// ---------------------------------------------------------------------------

function makeFloorTextures() {
  const size = 512;
  const rand = makeRng(8731);
  const base = makeCanvas(size, size);
  const ctx = base.ctx;

  ctx.fillStyle = '#8b8984';
  ctx.fillRect(0, 0, size, size);

  for (let i = 0; i < 2200; i += 1) {
    const x = rand() * size;
    const y = rand() * size;
    const r = 2 + rand() * 28;
    const v = 108 + Math.floor(rand() * 52);
    ctx.fillStyle = `rgba(${v},${v - 2},${v - 6},${0.02 + rand() * 0.05})`;
    ctx.beginPath();
    ctx.arc(x, y, r, 0, Math.PI * 2);
    ctx.fill();
  }

  for (let i = 0; i < 1600; i += 1) {
    const x = rand() * size;
    const y = rand() * size;
    const v = 74 + Math.floor(rand() * 150);
    ctx.fillStyle = `rgba(${v},${v},${v},${0.05 + rand() * 0.12})`;
    ctx.fillRect(x, y, 1.5, 1.5);
  }

  for (let i = 0; i < 9; i += 1) {
    const x = rand() * size;
    const y = rand() * size;
    const r = 28 + rand() * 74;
    const gradient = ctx.createRadialGradient(x, y, 2, x, y, r);
    gradient.addColorStop(0, 'rgba(62,60,56,0.18)');
    gradient.addColorStop(1, 'rgba(62,60,56,0)');
    ctx.fillStyle = gradient;
    ctx.beginPath();
    ctx.arc(x, y, r, 0, Math.PI * 2);
    ctx.fill();
  }

  // 4m 分仓缝
  ctx.strokeStyle = 'rgba(50,48,45,0.9)';
  ctx.lineWidth = 3;
  ctx.beginPath();
  ctx.moveTo(1, 0);
  ctx.lineTo(1, size);
  ctx.moveTo(0, 1);
  ctx.lineTo(size, 1);
  ctx.stroke();
  ctx.strokeStyle = 'rgba(158,155,148,0.55)';
  ctx.lineWidth = 1;
  ctx.beginPath();
  ctx.moveTo(4, 0);
  ctx.lineTo(4, size);
  ctx.moveTo(0, 4);
  ctx.lineTo(size, 4);
  ctx.stroke();

  const rough = makeCanvas(size, size);
  rough.ctx.fillStyle = '#c2c2c2';
  rough.ctx.fillRect(0, 0, size, size);
  for (let i = 0; i < 1600; i += 1) {
    const x = rand() * size;
    const y = rand() * size;
    const r = 2 + rand() * 12;
    const v = 168 + Math.floor(rand() * 70);
    rough.ctx.fillStyle = `rgba(${v},${v},${v},0.18)`;
    rough.ctx.beginPath();
    rough.ctx.arc(x, y, r, 0, Math.PI * 2);
    rough.ctx.fill();
  }
  rough.ctx.strokeStyle = 'rgba(96,96,96,0.9)';
  rough.ctx.lineWidth = 3;
  rough.ctx.beginPath();
  rough.ctx.moveTo(1, 0);
  rough.ctx.lineTo(1, size);
  rough.ctx.moveTo(0, 1);
  rough.ctx.lineTo(size, 1);
  rough.ctx.stroke();

  return { map: base.canvas, roughness: rough.canvas };
}

function makeConcreteWallTextures() {
  const size = 512;
  const rand = makeRng(4211);
  const base = makeCanvas(size, size);
  const ctx = base.ctx;

  ctx.fillStyle = '#a4a29d';
  ctx.fillRect(0, 0, size, size);

  for (let i = 0; i < 1400; i += 1) {
    const x = rand() * size;
    const y = rand() * size;
    const r = 3 + rand() * 22;
    const v = 148 + Math.floor(rand() * 42);
    ctx.fillStyle = `rgba(${v},${v - 1},${v - 6},${0.04 + rand() * 0.06})`;
    ctx.beginPath();
    ctx.arc(x, y, r, 0, Math.PI * 2);
    ctx.fill();
  }

  // 模板缝
  ctx.strokeStyle = 'rgba(120,118,112,0.55)';
  ctx.lineWidth = 2;
  for (let i = 1; i < 4; i += 1) {
    const y = (size / 4) * i;
    ctx.beginPath();
    ctx.moveTo(0, y);
    ctx.lineTo(size, y);
    ctx.stroke();
  }
  // 对拉螺栓孔
  for (let ix = 0; ix < 4; ix += 1) {
    for (let iy = 0; iy < 2; iy += 1) {
      const x = 64 + ix * 128;
      const y = 64 + iy * 256;
      ctx.fillStyle = 'rgba(96,94,90,0.7)';
      ctx.beginPath();
      ctx.arc(x, y, 3, 0, Math.PI * 2);
      ctx.fill();
    }
  }
  // 底部水痕
  for (let i = 0; i < 12; i += 1) {
    const x = rand() * size;
    const w = 6 + rand() * 26;
    const h = 60 + rand() * 190;
    const gradient = ctx.createLinearGradient(0, size, 0, size - h);
    gradient.addColorStop(0, 'rgba(96,92,84,0.22)');
    gradient.addColorStop(1, 'rgba(96,92,84,0)');
    ctx.fillStyle = gradient;
    ctx.fillRect(x, size - h, w, h);
  }

  const rough = makeCanvas(size, size);
  rough.ctx.fillStyle = '#d0d0d0';
  rough.ctx.fillRect(0, 0, size, size);
  for (let i = 0; i < 900; i += 1) {
    const x = rand() * size;
    const y = rand() * size;
    const r = 4 + rand() * 18;
    const v = 180 + Math.floor(rand() * 60);
    rough.ctx.fillStyle = `rgba(${v},${v},${v},0.2)`;
    rough.ctx.beginPath();
    rough.ctx.arc(x, y, r, 0, Math.PI * 2);
    rough.ctx.fill();
  }

  return { map: base.canvas, roughness: rough.canvas };
}

function makeCorrugatedTextures(baseColor, shadowColor, highlightColor) {
  const size = 256;
  const rand = makeRng(5521);
  const base = makeCanvas(size, size);
  const ctx = base.ctx;
  ctx.fillStyle = baseColor;
  ctx.fillRect(0, 0, size, size);

  const ribs = 4;
  const ribWidth = size / ribs;
  for (let i = 0; i < ribs; i += 1) {
    const x0 = i * ribWidth;
    const gradient = ctx.createLinearGradient(x0, 0, x0 + ribWidth, 0);
    gradient.addColorStop(0, shadowColor);
    gradient.addColorStop(0.28, highlightColor);
    gradient.addColorStop(0.55, baseColor);
    gradient.addColorStop(0.82, shadowColor);
    gradient.addColorStop(1, highlightColor);
    ctx.fillStyle = gradient;
    ctx.fillRect(x0, 0, ribWidth, size);
  }

  // 竖向污渍
  for (let i = 0; i < 40; i += 1) {
    const x = rand() * size;
    const w = 2 + rand() * 8;
    const h = 40 + rand() * 200;
    const y = rand() * (size - h);
    ctx.fillStyle = `rgba(40,44,48,${0.02 + rand() * 0.05})`;
    ctx.fillRect(x, y, w, h);
  }

  const rough = makeCanvas(size, size);
  rough.ctx.fillStyle = '#909090';
  rough.ctx.fillRect(0, 0, size, size);
  for (let i = 0; i < ribs; i += 1) {
    const x0 = i * ribWidth;
    const gradient = rough.ctx.createLinearGradient(x0, 0, x0 + ribWidth, 0);
    gradient.addColorStop(0, '#6a6a6a');
    gradient.addColorStop(0.3, '#b4b4b4');
    gradient.addColorStop(0.6, '#8c8c8c');
    gradient.addColorStop(0.85, '#646464');
    gradient.addColorStop(1, '#a8a8a8');
    rough.ctx.fillStyle = gradient;
    rough.ctx.fillRect(x0, 0, ribWidth, size);
  }

  return { map: base.canvas, roughness: rough.canvas };
}

function makeStageDeckTextures() {
  const size = 512;
  const rand = makeRng(3391);
  const base = makeCanvas(size, size);
  const ctx = base.ctx;
  ctx.fillStyle = '#4e3a29';
  ctx.fillRect(0, 0, size, size);

  const planks = 6;
  const plankHeight = size / planks;
  for (let i = 0; i < planks; i += 1) {
    const tone = 62 + Math.floor(rand() * 26);
    ctx.fillStyle = `rgb(${tone + 24},${tone + 4},${Math.max(18, tone - 16)})`;
    ctx.fillRect(0, i * plankHeight + 1, size, plankHeight - 2);
    // 木纹
    for (let g = 0; g < 26; g += 1) {
      const y = i * plankHeight + rand() * plankHeight;
      ctx.strokeStyle = `rgba(28,18,10,${0.06 + rand() * 0.1})`;
      ctx.lineWidth = 1;
      ctx.beginPath();
      ctx.moveTo(0, y);
      for (let x = 0; x <= size; x += 32) {
        ctx.lineTo(x, y + Math.sin((x + g * 17) * 0.03) * 1.6);
      }
      ctx.stroke();
    }
    ctx.fillStyle = 'rgba(18,12,8,0.85)';
    ctx.fillRect(0, i * plankHeight, size, 2);
  }

  const rough = makeCanvas(size, size);
  rough.ctx.fillStyle = '#c8c8c8';
  rough.ctx.fillRect(0, 0, size, size);
  for (let i = 0; i < 900; i += 1) {
    const x = rand() * size;
    const y = rand() * size;
    const v = 150 + Math.floor(rand() * 90);
    rough.ctx.fillStyle = `rgba(${v},${v},${v},0.25)`;
    rough.ctx.fillRect(x, y, 3 + rand() * 18, 1 + rand() * 2);
  }

  return { map: base.canvas, roughness: rough.canvas };
}

function makeRollerSlatTexture() {
  const size = 128;
  const rand = makeRng(9013);
  const base = makeCanvas(size, size);
  const ctx = base.ctx;
  ctx.fillStyle = '#6f767c';
  ctx.fillRect(0, 0, size, size);
  for (let y = 0; y < size; y += 10) {
    ctx.fillStyle = 'rgba(30,34,38,0.55)';
    ctx.fillRect(0, y, size, 2);
    ctx.fillStyle = 'rgba(196,204,210,0.32)';
    ctx.fillRect(0, y + 2, size, 2);
    ctx.fillStyle = 'rgba(60,66,72,0.25)';
    ctx.fillRect(0, y + 6, size, 3);
  }
  for (let i = 0; i < 120; i += 1) {
    const x = rand() * size;
    const y = rand() * size;
    ctx.fillStyle = `rgba(40,44,48,${0.02 + rand() * 0.06})`;
    ctx.fillRect(x, y, 1 + rand() * 3, 1 + rand() * 6);
  }
  return base.canvas;
}

function makeSignTexture() {
  const width = 512;
  const height = 128;
  const { canvas, ctx } = makeCanvas(width, height);
  ctx.fillStyle = '#0c1418';
  ctx.fillRect(0, 0, width, height);
  ctx.strokeStyle = 'rgba(88,214,222,0.85)';
  ctx.lineWidth = 4;
  ctx.strokeRect(6, 6, width - 12, height - 12);
  ctx.fillStyle = '#63e2ea';
  ctx.font = 'bold 68px Arial, Helvetica, sans-serif';
  ctx.textAlign = 'center';
  ctx.textBaseline = 'middle';
  ctx.fillText('CYPHER', width / 2, height / 2 - 6);
  ctx.font = '20px Arial, Helvetica, sans-serif';
  ctx.fillStyle = 'rgba(99,226,234,0.7)';
  ctx.fillText('WAREHOUSE  LIVE', width / 2, height - 26);
  return canvas;
}

// ---------------------------------------------------------------------------
// 材质
// ---------------------------------------------------------------------------

function buildMaterials() {
  const floor = makeFloorTextures();
  const wall = makeConcreteWallTextures();
  const corrugated = makeCorrugatedTextures('#6d7883', '#4a545e', '#8b96a1');
  const roof = makeCorrugatedTextures('#4f575e', '#363d43', '#66707a');
  const stage = makeStageDeckTextures();

  const floorMaterial = new THREE.MeshStandardMaterial({
    map: toTexture(floor.map, THREE.SRGBColorSpace),
    roughnessMap: toTexture(floor.roughness, THREE.NoColorSpace),
    color: 0xffffff,
    roughness: 1,
    metalness: 0.04,
  });

  const wallMaterial = new THREE.MeshStandardMaterial({
    map: toTexture(wall.map, THREE.SRGBColorSpace),
    roughnessMap: toTexture(wall.roughness, THREE.NoColorSpace),
    color: 0xffffff,
    roughness: 1,
    metalness: 0.02,
  });

  const corrugatedMaterial = new THREE.MeshStandardMaterial({
    map: toTexture(corrugated.map, THREE.SRGBColorSpace),
    roughnessMap: toTexture(corrugated.roughness, THREE.NoColorSpace),
    color: 0xffffff,
    metalness: 0.45,
    roughness: 1,
  });

  const roofMaterial = new THREE.MeshStandardMaterial({
    map: toTexture(roof.map, THREE.SRGBColorSpace),
    roughnessMap: toTexture(roof.roughness, THREE.NoColorSpace),
    color: 0xffffff,
    metalness: 0.4,
    roughness: 1,
  });

  const stageMaterial = new THREE.MeshStandardMaterial({
    map: toTexture(stage.map, THREE.SRGBColorSpace),
    roughnessMap: toTexture(stage.roughness, THREE.NoColorSpace),
    color: 0xffffff,
    roughness: 1,
    metalness: 0.08,
  });

  const rollerMaterial = new THREE.MeshStandardMaterial({
    map: toTexture(makeRollerSlatTexture(), THREE.SRGBColorSpace),
    color: 0xffffff,
    metalness: 0.55,
    roughness: 0.5,
  });

  const signMaterial = new THREE.MeshStandardMaterial({
    map: toTexture(makeSignTexture(), THREE.SRGBColorSpace),
    color: 0xffffff,
    roughness: 0.55,
    metalness: 0.2,
  });

  return {
    concreteFloor: floorMaterial,
    concreteWall: wallMaterial,
    corrugatedSteel: corrugatedMaterial,
    roofDeck: roofMaterial,
    stageDeck: stageMaterial,
    steelDark: new THREE.MeshStandardMaterial({ color: 0x2c3137, metalness: 0.82, roughness: 0.44 }),
    steelMid: new THREE.MeshStandardMaterial({ color: 0x5b636b, metalness: 0.78, roughness: 0.5 }),
    steelGalv: new THREE.MeshStandardMaterial({ color: 0x99a2aa, metalness: 0.72, roughness: 0.46 }),
    rollerSlat: rollerMaterial,
    signCyan: signMaterial,
    safetyPaint: new THREE.MeshStandardMaterial({ color: 0x2f6f75, metalness: 0.15, roughness: 0.62 }),
    lampLens: new THREE.MeshStandardMaterial({ color: 0xd8d6c8, metalness: 0.1, roughness: 0.35 }),
  };
}

// ---------------------------------------------------------------------------
// 墙体
// ---------------------------------------------------------------------------

function subtractHoles(spanMin, spanMax, holes) {
  let segments = [[spanMin, spanMax]];
  holes.forEach((hole) => {
    const next = [];
    segments.forEach((segment) => {
      const a = segment[0];
      const b = segment[1];
      if (hole.max <= a || hole.min >= b) {
        next.push([a, b]);
        return;
      }
      if (hole.min > a) next.push([a, hole.min]);
      if (hole.max < b) next.push([hole.max, b]);
    });
    segments = next;
  });
  return segments;
}

// axis 'x'：墙沿 X 延伸，位于固定 Z 平面；axis 'z'：墙沿 Z 延伸，位于固定 X 平面。
function addWallBand(parent, name, axis, planeCenter, thickness, spanMin, spanMax, yMin, yMax, holes, material, tile) {
  const segments = subtractHoles(spanMin, spanMax, holes || []);
  segments.forEach((segment, index) => {
    const length = segment[1] - segment[0];
    if (length <= 0.001) return;
    const center = (segment[0] + segment[1]) / 2;
    const midY = (yMin + yMax) / 2;
    if (axis === 'x') {
      addBox(parent, `${name}${index}`, [length, yMax - yMin, thickness], [center, midY, planeCenter], material, tile);
    } else {
      addBox(parent, `${name}${index}`, [thickness, yMax - yMin, length], [planeCenter, midY, center], material, tile);
    }
  });
}

function buildShell(parent, mats) {
  const shell = addGroup(parent, 'Shell');

  // 地坪：顶面 Y=0
  addBox(shell, 'FloorSlab', [24.8, 0.3, 32.8], [0, -0.15, 0], mats.concreteFloor, 4);

  const walls = addGroup(shell, 'Walls');

  // 北墙（-Z）：完整
  addWallBand(walls, 'WallNorthLow', 'x', -16.2, 0.4, -12.4, 12.4, 0, 2.4, [], mats.concreteWall, 2.4);
  addWallBand(walls, 'WallNorthUp', 'x', -16.2, 0.4, -12.4, 12.4, 2.4, 10.35, [], mats.corrugatedSteel, 0.8);

  // 南墙（+Z）：卷帘门洞口 X[-3,3]，Y[0,5]
  const southHoles = [{ min: -3, max: 3 }];
  addWallBand(walls, 'WallSouthLow', 'x', 16.2, 0.4, -12.4, 12.4, 0, 2.4, southHoles, mats.concreteWall, 2.4);
  addWallBand(walls, 'WallSouthMid', 'x', 16.2, 0.4, -12.4, 12.4, 2.4, 5.0, southHoles, mats.corrugatedSteel, 0.8);
  addWallBand(walls, 'WallSouthUp', 'x', 16.2, 0.4, -12.4, 12.4, 5.0, 10.35, [], mats.corrugatedSteel, 0.8);

  // 东墙（+X）：防火门洞口 Z[3.5,4.5]，Y[0,2.2]
  const eastHoles = [{ min: 3.5, max: 4.5 }];
  addWallBand(walls, 'WallEastLow', 'z', 12.2, 0.4, -16.4, 16.4, 0, 2.2, eastHoles, mats.concreteWall, 2.4);
  addWallBand(walls, 'WallEastHead', 'z', 12.2, 0.4, -16.4, 16.4, 2.2, 2.4, [], mats.concreteWall, 2.4);
  addWallBand(walls, 'WallEastUp', 'z', 12.2, 0.4, -16.4, 16.4, 2.4, 10.35, [], mats.corrugatedSteel, 0.8);

  // 西墙（-X）：完整
  addWallBand(walls, 'WallWestLow', 'z', -12.2, 0.4, -16.4, 16.4, 0, 2.4, [], mats.concreteWall, 2.4);
  addWallBand(walls, 'WallWestUp', 'z', -12.2, 0.4, -16.4, 16.4, 2.4, 10.35, [], mats.corrugatedSteel, 0.8);

  // 外侧壁柱
  [-12, -4, 4, 12].forEach((z, index) => {
    addBox(walls, `PilasterEast${index}`, [0.25, 10.35, 0.5], [12.525, 5.175, z], mats.concreteWall, 2.4);
    addBox(walls, `PilasterWest${index}`, [0.25, 10.35, 0.5], [-12.525, 5.175, z], mats.concreteWall, 2.4);
  });
  [-8, 0, 8].forEach((x, index) => {
    addBox(walls, `PilasterNorth${index}`, [0.5, 10.35, 0.25], [x, 5.175, -16.525], mats.concreteWall, 2.4);
  });
  [-8, 8].forEach((x, index) => {
    addBox(walls, `PilasterSouth${index}`, [0.5, 10.35, 0.25], [x, 5.175, 16.525], mats.concreteWall, 2.4);
  });

  // 女儿墙压顶
  const parapet = addGroup(shell, 'Parapet');
  addBox(parapet, 'CapSouth', [25.3, 0.2, 0.6], [0, 10.45, 16.2], mats.steelMid);
  addBox(parapet, 'CapNorth', [25.3, 0.2, 0.6], [0, 10.45, -16.2], mats.steelMid);
  addBox(parapet, 'CapEast', [0.6, 0.2, 31.7], [12.2, 10.45, 0], mats.steelMid);
  addBox(parapet, 'CapWest', [0.6, 0.2, 31.7], [-12.2, 10.45, 0], mats.steelMid);

  // 屋面板：底面 10.0，顶面 10.1
  addBox(shell, 'RoofDeck', [24.8, 0.1, 32.8], [0, 10.05, 0], mats.roofDeck, 1.0);

  return shell;
}

// ---------------------------------------------------------------------------
// 钢结构：柱、桁架、檩条
// ---------------------------------------------------------------------------

function buildStructure(parent, mats) {
  const structure = addGroup(parent, 'Structure');
  const trussZ = [-12, -6, 0, 6, 12];

  // 柱
  const columns = addGroup(structure, 'Columns');
  trussZ.forEach((z, index) => {
    [12, -12].forEach((side) => {
      const x = side > 0 ? 11.75 : -11.75;
      const tag = side > 0 ? 'E' : 'W';
      addBox(columns, `Column${tag}${index}`, [0.36, 8.5, 0.36], [x, 4.25, z], mats.steelDark);
      addBox(columns, `BasePlate${tag}${index}`, [0.62, 0.05, 0.62], [x, 0.025, z], mats.steelDark);
      addBox(columns, `CapPlate${tag}${index}`, [0.52, 0.06, 0.4], [x, 8.47, z], mats.steelDark);
    });
  });

  // 桁架
  const trusses = addGroup(structure, 'Trusses');
  trussZ.forEach((z, trussIndex) => {
    const truss = addGroup(trusses, `TrussZ${trussIndex === 0 ? 'North' : trussIndex === 4 ? 'South' : trussIndex}`);
    addBox(truss, 'BottomChord', [24.4, 0.25, 0.22], [0, 8.625, z], mats.steelDark);
    addBox(truss, 'TopChord', [24.4, 0.25, 0.22], [0, 9.725, z], mats.steelDark);

    for (let i = 0; i <= 6; i += 1) {
      const x = -12 + i * 4;
      addBox(truss, `Web${i}`, [0.14, 0.85, 0.14], [x, 9.175, z], mats.steelDark);
    }
    for (let i = 0; i < 6; i += 1) {
      const startX = -12 + i * 4 + 0.1;
      const endX = startX + 3.8;
      const length = Math.hypot(endX - startX, 0.79);
      const angle = Math.atan2(0.79, endX - startX);
      addBox(
        truss,
        `Diagonal${i}`,
        [length, 0.12, 0.12],
        [(startX + endX) / 2, 9.175, z],
        mats.steelDark,
        null,
        [0, 0, angle],
      );
    }
  });

  // 檩条（沿 Z）
  const purlins = addGroup(structure, 'Purlins');
  for (let i = 0; i <= 10; i += 1) {
    const x = -12 + i * 2.4;
    addBox(purlins, `Purlin${i}`, [0.16, 0.15, 32.4], [x, 9.925, 0], mats.steelDark);
  }

  // 墙内侧水平系杆
  [2.4, 5.2, 7.8].forEach((y, index) => {
    addBox(structure, `GirtsNorth${index}`, [24, 0.16, 0.12], [0, y, -15.94], mats.steelDark);
    addBox(structure, `GirtsEast${index}`, [0.12, 0.16, 32], [11.94, y, 0], mats.steelDark);
    addBox(structure, `GirtsWest${index}`, [0.12, 0.16, 32], [-11.94, y, 0], mats.steelDark);
  });

  return structure;
}

// ---------------------------------------------------------------------------
// 北侧舞台与台阶
// ---------------------------------------------------------------------------

function buildStage(parent, mats) {
  const stage = addGroup(parent, 'Stage');
  const deck = addGroup(stage, 'StageDeck');
  addBox(deck, 'StageBase', [22, 0.72, 6], [0, 0.36, -13], mats.concreteWall, 2.4);
  addBox(deck, 'StageSurface', [22, 0.08, 6], [0, 0.76, -13], mats.stageDeck, 1.2);

  // 前沿收边与侧封板（东端台阶处断开，避免挡住上台的最后一级踏步）
  addBox(deck, 'StageFasciaWest', [20.2, 0.8, 0.05], [-0.9, 0.4, -10.025], mats.steelDark);
  addBox(deck, 'StageFasciaEast', [0.2, 0.8, 0.05], [10.9, 0.4, -10.025], mats.steelDark);
  addBox(deck, 'StageNosing', [22.04, 0.05, 0.1], [0, 0.775, -10.0], mats.steelMid);
  addBox(deck, 'StageSideEast', [0.05, 0.8, 6], [11.025, 0.4, -13], mats.steelDark);
  addBox(deck, 'StageSideWest', [0.05, 0.8, 6], [-11.025, 0.4, -13], mats.steelDark);

  // 东端上舞台台阶：4 级 0.2m（三级踏步 + 舞台边沿），踏面 0.3m
  // 最高一级踏步紧贴舞台前沿 Z=-10，没有水平缝隙
  const steps = addGroup(stage, 'StageSteps');
  const stepX = 10.0;
  const stepWidth = 1.6;
  const riser = 0.2;
  const tread = 0.3;
  for (let i = 0; i < 3; i += 1) {
    const topY = riser * (i + 1);
    const northZ = -10 + tread * (2 - i);
    const southZ = northZ + tread;
    addBox(
      steps,
      `StageStep${i}`,
      [stepWidth, topY, tread],
      [stepX, topY / 2, (northZ + southZ) / 2],
      mats.concreteWall,
      2.4,
    );
    addBox(
      steps,
      `StageStepNosing${i}`,
      [stepWidth, 0.02, 0.06],
      [stepX, topY + 0.01, southZ - 0.03],
      mats.steelMid,
    );
  }

  return { stage, steps };
}

function buildStageBackdrop(parent, mats) {
  const backdrop = addGroup(parent, 'StageBackdrop');
  addBox(backdrop, 'PostWest', [0.16, 4.6, 0.16], [-6.2, 3.1, -15.88], mats.steelDark);
  addBox(backdrop, 'PostEast', [0.16, 4.6, 0.16], [6.2, 3.1, -15.88], mats.steelDark);
  addBox(backdrop, 'TopBeam', [12.56, 0.16, 0.16], [0, 5.32, -15.88], mats.steelDark);
  addBox(backdrop, 'BackdropPanel', [12, 3.8, 0.08], [0, 2.9, -15.9], mats.steelDark);
  addBox(backdrop, 'SignPlate', [4.6, 1.15, 0.04], [0, 3.6, -15.84], mats.signCyan);
  return backdrop;
}

// ---------------------------------------------------------------------------
// 西侧观察夹层与钢梯
// ---------------------------------------------------------------------------

function guardrailAlongZ(parent, name, x, zStart, zEnd, baseY, height, mats) {
  const group = addGroup(parent, name);
  const length = zEnd - zStart;
  const midZ = (zStart + zEnd) / 2;
  addBox(group, 'TopRail', [0.08, 0.06, length], [x, baseY + height - 0.03, midZ], mats.steelGalv);
  addBox(group, 'MidRail', [0.06, 0.05, length], [x, baseY + height * 0.52, midZ], mats.steelGalv);
  addBox(group, 'ToePlate', [0.06, 0.1, length], [x, baseY + 0.05, midZ], mats.steelDark);
  const postCount = Math.max(2, Math.round(length / 1.5) + 1);
  for (let i = 0; i < postCount; i += 1) {
    const z = zStart + (length * i) / (postCount - 1);
    addBox(group, `Post${i}`, [0.06, height, 0.06], [x, baseY + height / 2, z], mats.steelGalv);
  }
  return group;
}

function guardrailAlongX(parent, name, z, xStart, xEnd, baseY, height, mats) {
  const group = addGroup(parent, name);
  const length = xEnd - xStart;
  const midX = (xStart + xEnd) / 2;
  addBox(group, 'TopRail', [length, 0.06, 0.08], [midX, baseY + height - 0.03, z], mats.steelGalv);
  addBox(group, 'MidRail', [length, 0.05, 0.06], [midX, baseY + height * 0.52, z], mats.steelGalv);
  addBox(group, 'ToePlate', [length, 0.1, 0.06], [midX, baseY + 0.05, z], mats.steelDark);
  const postCount = Math.max(2, Math.round(length / 1.5) + 1);
  for (let i = 0; i < postCount; i += 1) {
    const x = xStart + (length * i) / (postCount - 1);
    addBox(group, `Post${i}`, [0.06, height, 0.06], [x, baseY + height / 2, z], mats.steelGalv);
  }
  return group;
}

function buildMezzanine(parent, mats) {
  const mezzanine = addGroup(parent, 'Mezzanine');
  const deck = addGroup(mezzanine, 'MezzanineDeck');

  // 楼板：X[-12,-8]，Z[-9.6,12.4]，顶面 3.6
  addBox(deck, 'FloorPlate', [4, 0.25, 22], [-10, 3.475, 1.4], mats.steelMid);
  addBox(deck, 'EdgeBeam', [0.25, 0.35, 22], [-8.2, 3.175, 1.4], mats.steelDark);
  addBox(deck, 'WallLedger', [0.18, 0.3, 22], [-11.9, 3.2, 1.4], mats.steelDark);

  const stations = [-6.5, -0.5, 5.5, 11.5];
  stations.forEach((z, index) => {
    addBox(deck, `SupportColumn${index}`, [0.25, 3.0, 0.25], [-8.2, 1.5, z], mats.steelDark);
    addBox(deck, `SupportBase${index}`, [0.5, 0.05, 0.5], [-8.2, 0.025, z], mats.steelDark);
    addBox(deck, `CrossBeam${index}`, [3.7, 0.2, 0.18], [-10.1, 3.25, z], mats.steelDark);
  });
  // 南北两端短托梁
  addBox(deck, 'EndBeamNorth', [3.7, 0.2, 0.18], [-10.1, 3.25, -9.42], mats.steelDark);
  addBox(deck, 'EndBeamSouth', [3.7, 0.2, 0.18], [-10.1, 3.25, 12.22], mats.steelDark);

  // 护栏：内侧 X=-8.05，楼梯口 Z[-9.6,-7.8] 留缺口
  const rail = addGroup(mezzanine, 'MezzanineGuardrail');
  guardrailAlongZ(rail, 'RailInner', -8.05, -7.8, 12.4, 3.6, 1.1, mats);
  guardrailAlongX(rail, 'RailNorth', -9.6, -12, -8.05, 3.6, 1.1, mats);
  guardrailAlongX(rail, 'RailSouth', 12.4, -12, -8.05, 3.6, 1.1, mats);

  return mezzanine;
}

function buildMezzanineStair(parent, mats) {
  const stair = addGroup(parent, 'MezzanineStair');
  const rise = 0.2;
  const run = 0.28;
  const treadCount = 17;
  const bottomX = -3.24;
  const topX = bottomX - treadCount * run; // -8.0
  const z0 = -9.6;
  const z1 = -7.8;
  const zc = (z0 + z1) / 2;
  const width = 1.8;
  const slope = (3.6 - 0.2) / (bottomX - topX);

  function nosingY(x) {
    return 0.2 + (bottomX - x) * slope;
  }

  // 踏步
  for (let n = 1; n <= treadCount; n += 1) {
    const top = rise * n;
    const frontX = bottomX - run * (n - 1);
    const backX = bottomX - run * n;
    addBox(
      stair,
      `Tread${n}`,
      [run, 0.06, width],
      [(frontX + backX) / 2, top - 0.03, zc],
      mats.steelGalv,
    );
    addBox(
      stair,
      `TreadNosing${n}`,
      [0.05, 0.02, width],
      [frontX - 0.02, top + 0.005, zc],
      mats.steelMid,
    );
  }

  // 梯梁
  const stringerLength = Math.hypot(bottomX - topX, 3.4);
  const stringerAngle = Math.atan2(3.4, topX - bottomX);
  [z0 + 0.06, z1 - 0.06].forEach((z, index) => {
    addBox(
      stair,
      `Stringer${index}`,
      [stringerLength, 0.3, 0.08],
      [(bottomX + topX) / 2, (nosingY(bottomX) + nosingY(topX)) / 2 - 0.15, z],
      mats.steelDark,
      null,
      [0, 0, stringerAngle],
    );
  });

  // 梯段中段支撑柱
  [z0 + 0.06, z1 - 0.06].forEach((z, index) => {
    const supportX = -5.6;
    const height = nosingY(supportX) - 0.3;
    addBox(stair, `SupportPost${index}`, [0.1, height, 0.1], [supportX, height / 2, z], mats.steelDark);
    addBox(stair, `SupportFoot${index}`, [0.32, 0.04, 0.32], [supportX, 0.02, z], mats.steelDark);
  });

  // 扶手（两侧）
  [z0 + 0.05, z1 - 0.05].forEach((z, index) => {
    addBox(
      stair,
      `Handrail${index}`,
      [stringerLength, 0.06, 0.06],
      [(bottomX + topX) / 2, (nosingY(bottomX) + nosingY(topX)) / 2 + 1.1, z],
      mats.steelGalv,
      null,
      [0, 0, stringerAngle],
    );
    [-3.4, -4.6, -5.8, -7.0, -7.95].forEach((x, postIndex) => {
      const baseY = nosingY(x) - 0.01;
      addBox(
        stair,
        `HandrailPost${index}${postIndex}`,
        [0.05, 1.1, 0.05],
        [x, baseY + 0.55, z],
        mats.steelGalv,
      );
    });
  });

  return stair;
}

// ---------------------------------------------------------------------------
// 南侧卷帘门（开启状态）
// ---------------------------------------------------------------------------

function buildRollerDoor(parent, mats) {
  const door = addGroup(parent, 'RollerDoor');

  // 导轨：贴洞口两侧壁，不占净宽
  addBox(door, 'RollerDoorGuideWest', [0.1, 5.7, 0.45], [-3.05, 2.85, 15.78], mats.steelDark);
  addBox(door, 'RollerDoorGuideEast', [0.1, 5.7, 0.45], [3.05, 2.85, 15.78], mats.steelDark);

  // 帘鼓与罩壳
  addBox(door, 'RollerDoorHousing', [6.8, 0.8, 0.65], [0, 6.05, 15.67], mats.steelMid);
  addCylinder(
    door,
    'RollerDoorCurtain',
    0.36,
    0.36,
    6.5,
    28,
    [0, 6.05, 15.67],
    mats.rollerSlat,
    [0, 0, Math.PI / 2],
  );
  addBox(door, 'RollerDoorBottomBar', [6.2, 0.12, 0.09], [0, 5.58, 15.4], mats.steelDark);
  addBox(door, 'RollerDoorLintel', [6.9, 0.12, 0.08], [0, 5.52, 15.4], mats.steelMid);

  return door;
}

function buildFireDoor(parent, mats) {
  const door = addGroup(parent, 'FireDoor');

  const frame = addGroup(door, 'FireDoorFrame');
  addBox(frame, 'JambNorth', [0.5, 2.28, 0.08], [12.2, 1.14, 3.46], mats.steelDark);
  addBox(frame, 'JambSouth', [0.5, 2.28, 0.08], [12.2, 1.14, 4.54], mats.steelDark);
  addBox(frame, 'Head', [0.5, 0.08, 1.16], [12.2, 2.24, 4.0], mats.steelDark);

  // 门扇：铰链在 Z=3.5 内侧，保留独立语义节点，运行期可整体绕 Y 轴开启
  const leaf = new THREE.Group();
  leaf.name = 'FireDoorLeaf';
  leaf.position.set(12.1, 0, 3.5);
  door.add(leaf);

  addBox(leaf, 'LeafPanel', [0.06, 2.14, 0.96], [0, 1.09, 0.49], mats.steelMid);
  addBox(leaf, 'LeafInset', [0.02, 1.6, 0.66], [0.04, 1.12, 0.49], mats.steelDark);
  addBox(leaf, 'Hinge0', [0.05, 0.12, 0.1], [-0.02, 1.85, 0.06], mats.steelGalv);
  addBox(leaf, 'Hinge1', [0.05, 0.12, 0.1], [-0.02, 0.35, 0.06], mats.steelGalv);
  addBox(leaf, 'Handle', [0.09, 0.05, 0.24], [0.09, 1.02, 0.86], mats.steelGalv);
  addBox(leaf, 'HandlePlate', [0.02, 0.24, 0.09], [0.06, 1.02, 0.9], mats.steelGalv);

  return door;
}

// ---------------------------------------------------------------------------
// 入口前场与室内细节
// ---------------------------------------------------------------------------

function buildEntranceApron(parent, mats) {
  const apron = addGroup(parent, 'EntranceApron');
  addBox(apron, 'ApronSlab', [14, 0.3, 4.1], [0, -0.15, 18.45], mats.concreteFloor, 4);
  addBox(apron, 'ApronEdge', [14, 0.06, 0.18], [0, 0.03, 20.38], mats.concreteWall, 2.4);
  addBox(apron, 'Canopy', [7.2, 0.16, 1.5], [0, 6.4, 17.2], mats.steelMid);
  addBox(apron, 'CanopyFascia', [7.24, 0.12, 0.08], [0, 6.36, 17.93], mats.steelDark);
  return apron;
}

function buildPendantLights(parent, mats) {
  const lights = addGroup(parent, 'PendantLights');
  const railX = [-6.5, 6.5];
  const lampZ = [-9.5, -3.5, 2.5, 8.5];

  railX.forEach((x, railIndex) => {
    addBox(lights, `Rail${railIndex}`, [0.08, 0.14, 24], [x, 8.06, 0], mats.steelDark);
    [-12, -6, 0, 6, 12].forEach((z, hangerIndex) => {
      addBox(lights, `Hanger${railIndex}${hangerIndex}`, [0.05, 0.4, 0.05], [x, 8.3, z], mats.steelDark);
    });
    lampZ.forEach((z, lampIndex) => {
      addBox(lights, `LampRod${railIndex}${lampIndex}`, [0.03, 0.45, 0.03], [x, 7.77, z], mats.steelDark);
      addCylinder(
        lights,
        `LampShade${railIndex}${lampIndex}`,
        0.1,
        0.36,
        0.26,
        20,
        [x, 7.52, z],
        mats.steelDark,
        null,
        true,
      );
      addCylinder(
        lights,
        `LampLens${railIndex}${lampIndex}`,
        0.11,
        0.11,
        0.03,
        20,
        [x, 7.38, z],
        mats.lampLens,
      );
    });
  });

  return lights;
}

function buildDetails(parent, mats) {
  const details = addGroup(parent, 'Details');

  // 地面 8m 空地环线（涂料，仅 4mm 厚）
  const ringGeometry = new THREE.RingGeometry(3.94, 4.0, 96);
  ringGeometry.rotateX(-Math.PI / 2);
  const ring = new THREE.Mesh(ringGeometry, mats.safetyPaint);
  ring.name = 'GroundRing';
  ring.position.set(0, 0.004, 0);
  details.add(ring);

  // 东墙线管
  addCylinder(details, 'ConduitEast', 0.05, 0.05, 30, 10, [11.84, 2.85, 0], mats.steelMid, [Math.PI / 2, 0, 0]);
  [-12, -4, 4, 12].forEach((z, index) => {
    addBox(details, `JunctionBox${index}`, [0.16, 0.24, 0.24], [11.82, 2.85, z], mats.steelMid);
  });

  return details;
}

// ---------------------------------------------------------------------------
// 入口
// ---------------------------------------------------------------------------

module.exports = function previewModule(moduleRoot, runtime) {
  runtime.helpers.clearGroup(moduleRoot);

  const root = new THREE.Group();
  root.name = 'CypherWarehouse';
  root.userData.assetBrief = ASSET_BRIEF;

  const mats = buildMaterials();

  buildShell(root, mats);
  buildStructure(root, mats);
  buildStage(root, mats);
  buildStageBackdrop(root, mats);
  buildMezzanine(root, mats);
  buildMezzanineStair(root, mats);
  buildRollerDoor(root, mats);
  buildFireDoor(root, mats);
  buildEntranceApron(root, mats);
  buildPendantLights(root, mats);
  buildDetails(root, mats);

  moduleRoot.add(root);
};
