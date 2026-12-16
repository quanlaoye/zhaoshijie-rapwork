/**
 * 方案 D：把 subwoofer-tower 的 DomedHoneycombGrille（两低音单元共用的网罩）
 * 替换为「带 alpha 遮罩的蜂窝贴图圆穹面」，其余几何/节点/材质原样保留。
 *
 * 用法：node replace_grille.mjs
 */
import { readFileSync, writeFileSync, existsSync, copyFileSync, statSync } from 'node:fs';
import path from 'node:path';
import { deflateSync } from 'node:zlib';
import { createHash } from 'node:crypto';

const DIR = path.dirname(new URL(import.meta.url).pathname.replace(/^\/([A-Za-z]:)/, '$1'));
const OUT = path.join(DIR, 'subwoofer-tower_30k.glb');
// 始终以「替换前的底版」为输入，保证可重复执行
const BASE_BAK = path.join(DIR, 'subwoofer-tower_30k.bak2.glb');
const SRC = existsSync(BASE_BAK) ? BASE_BAK : OUT;

const { NodeIO } = await import('@gltf-transform/core');
const { ALL_EXTENSIONS } = await import('@gltf-transform/extensions');
const { getBounds } = await import('@gltf-transform/functions');
const io = new NodeIO().registerExtensions(ALL_EXTENSIONS);

const MESH_NAME = 'DomedHoneycombGrille';
const MATERIAL_NAME = 'Graphite perforated metal';
const SEG = 96;      // 圆周分段
const RINGS = 8;     // 径向环数
const TEX = 1024;    // 贴图边长
const HEXR = 20;     // 六边形外接半径（像素）
const STRUT = 6;     // 网格筋宽（像素）

const meshTrisAll = (r) => r.listMeshes().reduce((a, m) => a + m.listPrimitives().reduce((b, p) => b + Math.floor(p.getIndices().getCount() / 3), 0), 0);
const instTris = (r) => {
	const use = new Map();
	const walk = (n) => { const m = n.getMesh(); if (m) use.set(m, (use.get(m) ?? 0) + 1); for (const c of n.listChildren()) walk(c); };
	for (const s of r.listScenes()) for (const n of s.listChildren()) walk(n);
	let t = 0;
	for (const [m, k] of use) t += m.listPrimitives().reduce((b, p) => b + Math.floor(p.getIndices().getCount() / 3), 0) * k;
	return t;
};

/* ---------------- 极简 PNG 编码（RGBA8） ---------------- */
const CRC_TABLE = (() => {
	const t = new Uint32Array(256);
	for (let n = 0; n < 256; n++) {
		let c = n;
		for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
		t[n] = c >>> 0;
	}
	return t;
})();
const crc32 = (buf) => {
	let c = 0xffffffff;
	for (let i = 0; i < buf.length; i++) c = CRC_TABLE[(c ^ buf[i]) & 0xff] ^ (c >>> 8);
	return (c ^ 0xffffffff) >>> 0;
};
const chunk = (type, data) => {
	const len = Buffer.alloc(4);
	len.writeUInt32BE(data.length, 0);
	const body = Buffer.concat([Buffer.from(type, 'ascii'), data]);
	const crc = Buffer.alloc(4);
	crc.writeUInt32BE(crc32(body), 0);
	return Buffer.concat([len, body, crc]);
};
function encodePNG(width, height, rgba) {
	const stride = width * 4;
	const raw = Buffer.alloc((stride + 1) * height);
	for (let y = 0; y < height; y++) {
		raw[y * (stride + 1)] = 0; // filter: none
		rgba.copy(raw, y * (stride + 1) + 1, y * stride, (y + 1) * stride);
	}
	const ihdr = Buffer.alloc(13);
	ihdr.writeUInt32BE(width, 0);
	ihdr.writeUInt32BE(height, 4);
	ihdr[8] = 8;  // bit depth
	ihdr[9] = 6;  // color type RGBA
	ihdr[10] = 0; ihdr[11] = 0; ihdr[12] = 0;
	return Buffer.concat([
		Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
		chunk('IHDR', ihdr),
		chunk('IDAT', deflateSync(raw, { level: 9 })),
		chunk('IEND', Buffer.alloc(0)),
	]);
}

/* ---------------- 生成蜂窝遮罩贴图 ----------------
 * 三族 60° 交错的平行线取最小距离 → 天然形成六边形（honeycomb）格。
 * RGB = 白色（由材质的深石墨底色染色），A = 遮罩（MASK 模式，0/255）。
 */
function buildHoneycomb() {
	const W = TEX, H = TEX;
	const rgba = Buffer.alloc(W * H * 4);
	const half = W / 2;
	const R = HEXR;                     // 六边形外接半径（px）
	const wStep = 1.5 * R;              // 列间距
	const hStep = Math.sqrt(3) * R;     // 行间距
	const apothem = (Math.sqrt(3) / 2) * R;
	const s3 = Math.sqrt(3) / 2;
	for (let y = 0; y < H; y++) {
		for (let x = 0; x < W; x++) {
			let hit = 0;
			for (let sy = 0; sy < 2; sy++) {
				for (let sx = 0; sx < 2; sx++) {
					const px = x + 0.25 + sx * 0.5 - half;
					const py = y + 0.25 + sy * 0.5 - half;
					const rr = Math.hypot(px, py) / half;
					if (rr > 1.0) continue;          // 圆外全透明
					if (rr > 0.972) { hit++; continue; } // 外圈实心包边
					// 取最近六边形中心的“到边内距”，最大化者即为所属单元
					const col0 = Math.round(px / wStep);
					let inset = -1e9;
					for (let dc = -1; dc <= 1; dc++) {
						const c = col0 + dc;
						const offY = Math.abs(c) % 2 === 1 ? hStep / 2 : 0;
						const r0 = Math.round((py - offY) / hStep);
						for (let dr = -1; dr <= 1; dr++) {
							const dx = px - c * wStep;
							const dy = py - ((r0 + dr) * hStep + offY);
							const iv = Math.min(
								apothem - Math.abs(dx),
								apothem - Math.abs(0.5 * dx + s3 * dy),
								apothem - Math.abs(-0.5 * dx + s3 * dy),
							);
							if (iv > inset) inset = iv;
						}
					}
					if (inset < STRUT / 2) hit++; // 靠近格边 → 筋条
				}
			}
			const a = hit >= 2 ? 255 : 0; // 4 采样中 ≥2 命中
			const i = (y * W + x) * 4;
			rgba[i] = 255; rgba[i + 1] = 255; rgba[i + 2] = 255; rgba[i + 3] = a;
		}
	}
	return { png: encodePNG(W, H, rgba), rgba };
}

/* ---------------- 生成穹面网格 ---------------- */
function buildDome(bbox) {
	const cx = (bbox.min[0] + bbox.max[0]) / 2;
	const cy = (bbox.min[1] + bbox.max[1]) / 2;
	const rx = (bbox.max[0] - bbox.min[0]) / 2;
	const ry = (bbox.max[1] - bbox.min[1]) / 2;
	const zFront = bbox.max[2];       // 穹顶中心
	const zRim = bbox.max[2] - 0.017; // 边缘（原网罩前表面边缘 0.345）

	const pos = [];
	const nrm = [];
	const uv = [];
	const idx = [];
	// 中心点
	pos.push(cx, cy, zFront);
	nrm.push(0, 0, 1);
	uv.push(0.5, 0.5);
	for (let r = 1; r <= RINGS; r++) {
		const t = r / RINGS;
		for (let s = 0; s < SEG; s++) {
			const a = (s / SEG) * Math.PI * 2;
			const x = cx + Math.cos(a) * rx * t;
			const y = cy + Math.sin(a) * ry * t;
			const rr = t * t; // r^2 抛物穹面
			pos.push(x, y, zFront - (zFront - zRim) * rr);
			// 近似法线（抛物穹面斜率）
			const dz = (2 * (zFront - zRim) * t) / Math.min(rx, ry);
			nrm.push(Math.cos(a) * dz, Math.sin(a) * dz, 1);
			uv.push((x - bbox.min[0]) / (rx * 2), 1 - (y - bbox.min[1]) / (ry * 2));
		}
	}
	// 法线归一化
	for (let i = 0; i < nrm.length; i += 3) {
		const l = Math.hypot(nrm[i], nrm[i + 1], nrm[i + 2]) || 1;
		nrm[i] /= l; nrm[i + 1] /= l; nrm[i + 2] /= l;
	}
	// 面：中心扇
	for (let s = 0; s < SEG; s++) {
		const a = 1 + s;
		const b = 1 + ((s + 1) % SEG);
		idx.push(0, a, b); // 逆时针朝 +Z
	}
	// 面：环带
	for (let r = 1; r < RINGS; r++) {
		const base = 1 + (r - 1) * SEG;
		const next = 1 + r * SEG;
		for (let s = 0; s < SEG; s++) {
			const s2 = (s + 1) % SEG;
			const a = base + s, b = base + s2, c = next + s, d = next + s2;
			idx.push(a, c, d);
			idx.push(a, d, b);
		}
	}
	return {
		pos: new Float32Array(pos),
		nrm: new Float32Array(nrm),
		uv: new Float32Array(uv),
		idx: new Uint32Array(idx),
	};
}

/* ---------------- 主流程 ---------------- */
if (!existsSync(BASE_BAK)) copyFileSync(OUT, BASE_BAK);
const doc = await io.read(SRC);
const root = doc.getRoot();

const mesh = root.listMeshes().find((m) => m.getName() === MESH_NAME);
if (!mesh) throw new Error(`未找到 mesh: ${MESH_NAME}`);

// 1) 记录替换前状态
const oldPrims = mesh.listPrimitives();
const pos0 = oldPrims[0].getAttribute('POSITION').getArray();
let bbox = { min: [Infinity, Infinity, Infinity], max: [-Infinity, -Infinity, -Infinity] };
for (const p of oldPrims) {
	const a = p.getAttribute('POSITION').getArray();
	for (let v = 0; v < a.length; v += 3) for (let k = 0; k < 3; k++) { bbox.min[k] = Math.min(bbox.min[k], a[v + k]); bbox.max[k] = Math.max(bbox.max[k], a[v + k]); }
}
const oldTris = oldPrims.reduce((a, p) => a + Math.floor(p.getIndices().getCount() / 3), 0);
const mat = root.listMaterials().find((m) => m.getName() === MATERIAL_NAME);

const beforeOther = new Map();
for (const m of root.listMeshes()) {
	if (m === mesh) continue;
	beforeOther.set(m.getName(), m.listPrimitives().reduce((a, p) => a + Math.floor(p.getIndices().getCount() / 3), 0));
}
const beforeBounds = getBounds(root.getDefaultScene() ?? root.listScenes()[0]);
const beforeTree = (() => {
	const lines = [];
	const walk = (n, d) => {
		lines.push(`${d}|${n.getName()}|${n.getMesh() ? n.getMesh().getName() : '-'}|${n.getTranslation().join(',')}|${n.getRotation().join(',')}|${n.getScale().join(',')}`);
		for (const c of n.listChildren()) walk(c, d + 1);
	};
	for (const s of root.listScenes()) for (const n of s.listChildren()) walk(n, 1);
	return lines;
})();
const beforeMatSig = root.listMaterials().filter((m) => m !== mat).map((m) => `${m.getName()}|${m.getBaseColorFactor().join(',')}|${m.getMetallicFactor()}|${m.getRoughnessFactor()}`);
const beforeTexHashes = root.listTextures().map((t) => createHash('sha1').update(Buffer.from(t.getImage())).digest('hex'));

// 2) 生成贴图与几何
const beforeInst = instTris(root);
const t0 = Date.now();
const { png, rgba } = buildHoneycomb();
const tex = doc.createTexture('honeycomb-mask').setImage(png).setMimeType('image/png');
const dome = buildDome(bbox);

// 3) 替换 primitive
for (const p of oldPrims) p.dispose();
const prim = doc.createPrimitive();
prim.setAttribute('POSITION', doc.createAccessor().setType('VEC3').setArray(dome.pos));
prim.setAttribute('NORMAL', doc.createAccessor().setType('VEC3').setArray(dome.nrm));
prim.setAttribute('TEXCOORD_0', doc.createAccessor().setType('VEC2').setArray(dome.uv));
prim.setIndices(doc.createAccessor().setType('SCALAR').setArray(dome.idx));
prim.setMaterial(mat);
mesh.addPrimitive(prim);

// 4) 材质：沿用原「Graphite perforated metal」底色/金属参数，改为 alpha 遮罩 + 双面
mat
	.setBaseColorTexture(tex)
	.setAlphaMode('MASK')
	.setAlphaCutoff(0.5)
	.setDoubleSided(true);

// 5) 备份 + 写出
const buf = await io.writeBinary(doc);
writeFileSync(OUT, buf);

/* ---------------- 校验 ---------------- */
const outDoc = await io.read(OUT);
const outRoot = outDoc.getRoot();
const outMesh = outRoot.listMeshes().find((m) => m.getName() === MESH_NAME);
const outPrim = outMesh.listPrimitives()[0];
const outTris = outMesh.listPrimitives().reduce((a, p) => a + Math.floor(p.getIndices().getCount() / 3), 0);
const outA = outPrim.getAttribute('POSITION').getArray();
let ob = { min: [Infinity, Infinity, Infinity], max: [-Infinity, -Infinity, -Infinity] };
for (let v = 0; v < outA.length; v += 3) for (let k = 0; k < 3; k++) { ob.min[k] = Math.min(ob.min[k], outA[v + k]); ob.max[k] = Math.max(ob.max[k], outA[v + k]); }

const otherSame = [...beforeOther].every(([name, t]) => {
	const m = outRoot.listMeshes().find((x) => x.getName() === name);
	return m && m.listPrimitives().reduce((a, p) => a + Math.floor(p.getIndices().getCount() / 3), 0) === t;
});
const treeSame = JSON.stringify(beforeTree) === JSON.stringify((() => {
	const lines = [];
	const walk = (n, d) => {
		lines.push(`${d}|${n.getName()}|${n.getMesh() ? n.getMesh().getName() : '-'}|${n.getTranslation().join(',')}|${n.getRotation().join(',')}|${n.getScale().join(',')}`);
		for (const c of n.listChildren()) walk(c, d + 1);
	};
	for (const s of outRoot.listScenes()) for (const n of s.listChildren()) walk(n, 1);
	return lines;
})());
const matSigSame = JSON.stringify(beforeMatSig) === JSON.stringify(
	outRoot.listMaterials().filter((m) => m.getName() !== MATERIAL_NAME).map((m) => `${m.getName()}|${m.getBaseColorFactor().join(',')}|${m.getMetallicFactor()}|${m.getRoughnessFactor()}`),
);
const afterBounds = getBounds(outRoot.getDefaultScene() ?? outRoot.listScenes()[0]);
const outSize = statSync(OUT).size / 1048576;
const alphaPixels = (() => {
	let n = 0;
	for (let i = 3; i < rgba.length; i += 4) if (rgba[i] > 127) n++;
	return (n / (TEX * TEX)) * 100;
})();

const checks = [];
const check = (name, pass, detail) => checks.push({ name, pass, detail });
check('节点层级/名称/变换完整', treeSame, `${outRoot.listNodes().length} 节点`);
check('其余 mesh 面数不变', otherSame, `${beforeOther.size} 个 mesh`);
check('其余材质不变', matSigSame, `${outRoot.listMaterials().length - 1} 个材质`);
const outTexHashes = outRoot.listTextures().map((t) => createHash('sha1').update(Buffer.from(t.getImage())).digest('hex'));
const origTexKept = beforeTexHashes.every((h) => outTexHashes.includes(h));
check('原贴图保留 + 新贴图内嵌', origTexKept && outRoot.listTextures().some((t) => t.getMimeType() === 'image/png'), `${outRoot.listTextures().length} 张（原 ${beforeTexHashes.length} + 新 1），PNG ${(png.length / 1024).toFixed(1)} KB`);
check('文件 ≤ 10MB', outSize <= 10, `${outSize.toFixed(3)} MB`);
check('编辑器口径远低于 30,000', instTris(outRoot) < 30000, `${instTris(outRoot)}`);
const alignDev = Math.max(
	Math.abs(ob.min[0] - bbox.min[0]), Math.abs(ob.max[0] - bbox.max[0]),
	Math.abs(ob.min[1] - bbox.min[1]), Math.abs(ob.max[1] - bbox.max[1]),
	Math.abs(ob.max[2] - bbox.max[2]),
);
check('新网罩位置/尺寸对齐原网罩', alignDev < 0.002, `最大偏差 ${alignDev.toFixed(5)} m`);

console.log('\n' + '─'.repeat(76));
console.log('  subwoofer-tower 网罩替换（方案 D：alpha 蜂窝遮罩穹面）');
console.log('─'.repeat(76));
console.log(`  原网罩：${oldTris} 面（2 primitive：穿孔底板 + 1,627 个蜂窝钢环），无 UV`);
console.log(`  新网罩：${outTris} 面（${SEG} 段 × ${RINGS} 环穹面），UV 已生成`);
console.log(`  贴图  ：${TEX}×${TEX} PNG，六边形 R=${HEXR}px（对边距 ${(Math.sqrt(3) * HEXR).toFixed(1)}px，约 ${Math.round(TEX / (1.5 * HEXR))} 格跨径）/ 筋宽 ${STRUT}px，实体覆盖率 ${alphaPixels.toFixed(1)}%，体积 ${(png.length / 1024).toFixed(1)} KB（已内嵌）`);
console.log(`  材质  ：沿用「${MATERIAL_NAME}」metallic=${mat.getMetallicFactor()} roughness=${mat.getRoughnessFactor()}，底色 (${mat.getBaseColorFactor().map((x) => x.toFixed(3)).join(', ')})`);
console.log(`          alphaMode=MASK（cutoff 0.5）、doubleSided=true`);
console.log(`  尺寸  ：X ${(bbox.max[0] - bbox.min[0]).toFixed(4)} → ${(ob.max[0] - ob.min[0]).toFixed(4)}  Y ${(bbox.max[1] - bbox.min[1]).toFixed(4)} → ${(ob.max[1] - ob.min[1]).toFixed(4)}  Z ${(bbox.max[2] - bbox.min[2]).toFixed(4)} → ${(ob.max[2] - ob.min[2]).toFixed(4)}`);
console.log('─'.repeat(76));
console.log(`  我方口径面数  ：${meshTrisAll(outRoot)}`);
console.log(`  编辑器口径面数：${instTris(outRoot)}（替换前 ${beforeInst}）`);
console.log(`  模型边界框    ：X=${(afterBounds.max[0] - afterBounds.min[0]).toFixed(3)} Y=${(afterBounds.max[1] - afterBounds.min[1]).toFixed(3)} Z=${(afterBounds.max[2] - afterBounds.min[2]).toFixed(3)}（替换前 X=${(beforeBounds.max[0] - beforeBounds.min[0]).toFixed(3)} Y=${(beforeBounds.max[1] - beforeBounds.min[1]).toFixed(3)} Z=${(beforeBounds.max[2] - beforeBounds.min[2]).toFixed(3)}）`);
console.log(`  导出          ：subwoofer-tower_30k.glb  ${outSize.toFixed(3)} MB`);
for (const c of checks) console.log(`  ${c.pass ? '[PASS]' : '[FAIL]'} ${c.name.padEnd(26, ' ')} ${c.detail}`);
console.log('─'.repeat(76));
console.log(checks.every((c) => c.pass) ? '  结果：全部校验通过。\n' : '  结果：存在未通过项。\n');
process.exitCode = checks.every((c) => c.pass) ? 0 : 1;
