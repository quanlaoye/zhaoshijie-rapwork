/**
 * 造世界编辑器资产减面脚本
 * 目标：单文件总三角面数 <= 30,000（我方口径 = 唯一 mesh 三角面合计）
 *       「造世界编辑器」口径 = 按节点渲染实例累计三角面（同一 mesh 被多个节点复用会重复计）
 * 保留：节点层级/名称、PBR 材质/颜色/自发光/贴图、尺寸比例与原点
 *
 * 用法：
 *   node reduce_faces.mjs                          # 批量处理超标且未处理过的 .glb
 *   node reduce_faces.mjs a.glb --u=24300 --i=29300 --range=24000:25000
 */
import { existsSync, readdirSync, statSync, writeFileSync, copyFileSync } from 'node:fs';
import { execSync } from 'node:child_process';
import path from 'node:path';
import { createHash } from 'node:crypto';

const DIR = path.dirname(new URL(import.meta.url).pathname.replace(/^\/([A-Za-z]:)/, '$1'));
const HARD_LIMIT = 30000;   // 编辑器硬限制
const EDITOR_TARGET = 29300; // 模拟编辑器口径目标（留 ~700 面安全余量）
const EDITOR_MAX = 29800;    // 模拟编辑器口径允许上限
const MIN_PRIM_TRIS = 24;    // 极小部件保护下限
const OUT_SUFFIX = '_30k';

/* ---------------- 依赖自动安装 ---------------- */
const REQUIRED = ['@gltf-transform/core', '@gltf-transform/extensions', '@gltf-transform/functions', 'meshoptimizer'];
function ensureDeps() {
	const missing = REQUIRED.filter((n) => !existsSync(path.join(DIR, 'node_modules', ...n.split('/'))));
	if (missing.length === 0) return;
	console.log(`[deps] 缺少依赖：${missing.join(', ')}，正在自动安装 ...`);
	execSync(`npm install ${REQUIRED.join(' ')} --no-audit --no-fund`, { cwd: DIR, stdio: 'inherit' });
}
ensureDeps();

const { NodeIO } = await import('@gltf-transform/core');
const { ALL_EXTENSIONS } = await import('@gltf-transform/extensions');
const { getBounds, weldPrimitive, simplifyPrimitive } = await import('@gltf-transform/functions');
const { MeshoptSimplifier } = await import('meshoptimizer');

const io = new NodeIO().registerExtensions(ALL_EXTENSIONS);

/* ---------------- 工具函数 ---------------- */
const countTris = (prim) => {
	const idx = prim.getIndices();
	const pos = prim.getAttribute('POSITION');
	const n = idx ? idx.getCount() : pos ? pos.getCount() : 0;
	return Math.floor(n / 3);
};
const meshTris = (mesh) => mesh.listPrimitives().reduce((a, p) => a + countTris(p), 0);
const totalTris = (root) => root.listMeshes().reduce((a, m) => a + meshTris(m), 0);
const totalVerts = (root) =>
	root.listMeshes().reduce((a, m) => a + m.listPrimitives().reduce((b, p) => b + p.getAttribute('POSITION').getCount(), 0), 0);

/** 每个 mesh 被多少个节点引用（编辑器按实例渲染，复用会重复计数） */
function meshUseCounts(root) {
	const use = new Map();
	const walk = (node) => {
		const m = node.getMesh();
		if (m) use.set(m, (use.get(m) ?? 0) + 1);
		for (const c of node.listChildren()) walk(c);
	};
	for (const s of root.listScenes()) for (const n of s.listChildren()) walk(n);
	return use;
}

/** 模拟编辑器口径：按节点引用累计三角面 */
function instanceTris(root) {
	const use = meshUseCounts(root);
	let t = 0;
	for (const [mesh, k] of use) t += meshTris(mesh) * k;
	return t;
}

const hashBuffer = (buf) => createHash('sha1').update(Buffer.from(buf)).digest('hex');
const round = (n, d = 4) => Number(n.toFixed(d));

function treeSignature(root) {
	const lines = [];
	const walk = (node, depth) => {
		const t = node.getTranslation().map((n) => n.toFixed(6)).join(',');
		const r = node.getRotation().map((n) => n.toFixed(6)).join(',');
		const s = node.getScale().map((n) => n.toFixed(6)).join(',');
		lines.push(`${depth}|${node.getName()}|${node.getMesh() ? node.getMesh().getName() : '-'}|${t}|${r}|${s}`);
		for (const c of node.listChildren()) walk(c, depth + 1);
	};
	for (const scene of root.listScenes()) {
		lines.push(`SCENE|${scene.getName()}`);
		for (const n of scene.listChildren()) walk(n, 1);
	}
	return lines;
}

function materialSignature(root) {
	return root.listMaterials().map((m) => {
		const ext = m.listExtensions().map((e) => `${e.extensionName}:${JSON.stringify(e.toJSON?.() ?? {})}`).join(';');
		return [
			m.getName(),
			m.getBaseColorFactor().map((n) => n.toFixed(4)).join(','),
			m.getEmissiveFactor().map((n) => n.toFixed(4)).join(','),
			m.getAlphaMode(),
			m.getDoubleSided(),
			m.getMetallicFactor().toFixed(4),
			m.getRoughnessFactor().toFixed(4),
			ext,
		].join('|');
	});
}

function textureSignature(root) {
	return root.listTextures().map((t) => `${t.getMimeType()}:${hashBuffer(t.getImage())}`);
}

function boundsOf(root) {
	const scene = root.getDefaultScene() ?? root.listScenes()[0];
	const { min, max } = getBounds(scene);
	return {
		min,
		max,
		size: [max[0] - min[0], max[1] - min[1], max[2] - min[2]],
		center: [(max[0] + min[0]) / 2, (max[1] + min[1]) / 2, (max[2] + min[2]) / 2],
	};
}

function snapshot(root) {
	return {
		tris: totalTris(root),
		instTris: instanceTris(root),
		verts: totalVerts(root),
		meshCount: root.listMeshes().length,
		primCount: root.listMeshes().reduce((a, m) => a + m.listPrimitives().length, 0),
		nodeCount: root.listNodes().length,
		matCount: root.listMaterials().length,
		texCount: root.listTextures().length,
		instanced: [...meshUseCounts(root)].filter(([, k]) => k > 1).map(([m, k]) => `${m.getName()}×${k}`),
		bounds: boundsOf(root),
		tree: treeSignature(root),
		mats: materialSignature(root),
		texs: textureSignature(root),
	};
}

/* ---------------- 面数预算分配 ----------------
 * 设 mesh i 的源面数 w_i、被节点引用次数 k_i、目标面数 m_i：
 *   我方口径   U = Σ m_i
 *   编辑器口径 I = Σ k_i·m_i
 * 同时满足 U≈U*、I≈I*。对复用 mesh 施加额外削减系数 c^(k_i-1)，
 * 通过二分 c 使 I 落到编辑器预算内（复用越多，单份几何削得越狠）。
 */
function makeAllocation(root, U, I) {
	const use = meshUseCounts(root);
	const meshes = root.listMeshes().map((m) => ({ mesh: m, w: meshTris(m), k: use.get(m) ?? 1 }));
	const W = meshes.reduce((a, m) => a + m.w, 0);
	if (!meshes.some((m) => m.k > 1)) {
		// 无复用：两种口径一致，按面数等比分配
		return new Map(meshes.map((m) => [m.mesh, (m.w * U) / W]));
	}
	const want = Math.max(0, I - U);
	const ratio = (c) => {
		const den = meshes.reduce((a, m) => a + m.w * Math.pow(c, m.k - 1), 0);
		const r = U / den;
		const D = meshes.reduce((a, m) => a + (m.k - 1) * r * m.w * Math.pow(c, m.k - 1), 0);
		return { r, D };
	};
	let lo = 1e-5;
	let hi = 1;
	if (ratio(hi).D <= want) {
		const { r } = ratio(hi);
		return new Map(meshes.map((m) => [m.mesh, r * m.w]));
	}
	for (let i = 0; i < 90; i++) {
		const mid = Math.sqrt(lo * hi);
		if (ratio(mid).D > want) hi = mid;
		else lo = mid;
	}
	const c = Math.sqrt(lo * hi);
	const { r } = ratio(c);
	return new Map(meshes.map((m) => [m.mesh, r * m.w * Math.pow(c, m.k - 1)]));
}

/* ---------------- 单次减面尝试 ---------------- */
/**
 * @param {number} scale  对分配结果的整体缩放（用于把结果精确调到目标面数）
 * @param {number} error  meshopt 允许的最大形变误差（相对模型尺寸）
 */
async function attempt(srcPath, U, I, scale, error) {
	const doc = await io.read(srcPath);
	const root = doc.getRoot();

	// 1) 焊接重复顶点（只在 primitive 内部合并，不跨节点/材质，不改变外观）
	for (const mesh of root.listMeshes()) {
		for (const prim of mesh.listPrimitives()) {
			if (prim.getMode() !== 4) continue;
			try {
				weldPrimitive(prim, { overwrite: true });
			} catch {
				/* 保留原样 */
			}
		}
	}

	// 2) 按分配表逐 primitive 简化，不触碰 node / material / texture
	const alloc = makeAllocation(root, U, I);
	for (const mesh of root.listMeshes()) {
		const mt = meshTris(mesh);
		const T = (alloc.get(mesh) ?? 0) * scale;
		if (mt === 0 || T >= mt) continue;
		for (const prim of mesh.listPrimitives()) {
			if (prim.getMode() !== 4) continue;
			const tris = countTris(prim);
			if (tris === 0) continue;
			const target = Math.max(Math.min(MIN_PRIM_TRIS, tris), Math.min(tris, Math.round((tris * T) / mt)));
			if (target >= tris) continue;
			try {
				simplifyPrimitive(prim, { simplifier: MeshoptSimplifier, ratio: target / tris, error, lockBorder: false });
			} catch (e) {
				console.warn(`  ! primitive 简化失败（已保留原样）：${e.message}`);
			}
		}
	}

	return { doc, tris: totalTris(root), instTris: instanceTris(root), verts: totalVerts(root), scale, error };
}

/* ---------------- 搜索满足双口径的参数 ---------------- */
/**
 * meshopt 的 target_count（由分配比例决定）负责“削多少”，target_error 只限制“最多削到多大形变”。
 * 策略：误差从紧到松逐级尝试 → 每级先探该误差下面数地板 → 地板低于目标后二分 scale 精确落点。
 */
async function search(srcPath, U, I, range, label) {
	const [lowU, highU] = range;
	const tried = new Map();
	const run = async (scale, error) => {
		const key = `${scale.toFixed(6)}|${error}`;
		if (tried.has(key)) return tried.get(key);
		const res = await attempt(srcPath, U, I, scale, error);
		tried.set(key, res);
		process.stdout.write(
			`  · ${label} scale=${scale.toFixed(3)} error=${error.toExponential(1)} => 我方 ${res.tris} / 编辑器 ${res.instTris} 面\n`,
		);
		return res;
	};

	let best = null;
	const consider = (r) => {
		if (!best || Math.abs(r.tris - U) < Math.abs(best.tris - U)) best = r;
	};
	const goodEnough = (r) =>
		r.tris >= lowU && r.tris <= highU && r.instTris <= EDITOR_MAX && Math.abs(r.tris - U) <= 150;

	const errors = [1e-4, 3e-4, 5e-4, 1e-3, 2e-3, 4e-3, 8e-3, 1.5e-2, 3e-2, 6e-2, 1.2e-1];
	for (const error of errors) {
		const floor = await run(0.03, error);
		consider(floor);
		if (floor.tris > U) continue; // 削得不够，换更宽松的误差
		if (goodEnough(floor)) break;

		let lo = 0.03;
		let hi = 1.6;
		for (let i = 0; i < 10; i++) {
			const mid = (lo + hi) / 2;
			const res = await run(mid, error);
			consider(res);
			if (goodEnough(res)) return res;
			if (res.tris > U) hi = mid;
			else lo = mid;
		}
		if (best && goodEnough(best)) break;
	}
	return best;
}

/* ---------------- 单文件处理 ---------------- */
async function processFile(info, opts) {
	const srcPath = path.join(DIR, info.file);
	const baseName = path.basename(info.file, '.glb');
	const outName = `${baseName}${OUT_SUFFIX}.glb`;
	const outPath = path.join(DIR, outName);

	const srcDoc = await io.read(srcPath);
	const s = snapshot(srcDoc.getRoot());
	s.sizeMB = statSync(srcPath).size / 1048576;

	// 含复用 mesh 的资产默认走“安全模式”：降低我方口径目标，给复用几何留出预算
	const instanced = s.instanced.length > 0;
	const U = opts.u ?? (instanced ? 24300 : 28300);
	const range = opts.range ?? (instanced ? [24000, 25000] : [26000, 28500]);
	const I = opts.i ?? EDITOR_TARGET;

	console.log(`\n${'='.repeat(78)}`);
	console.log(`▶ 处理：${info.file}`);
	console.log(`  源：${s.tris} 面（我方口径） / ${s.instTris} 面（编辑器口径） | ${s.verts} 顶点`);
	console.log(`      ${s.meshCount} mesh / ${s.primCount} primitive / ${s.nodeCount} node / ${s.matCount} 材质 / ${s.texCount} 贴图`);
	if (instanced) console.log(`      ⚠ 存在 mesh 复用（编辑器会按实例重复计数）：${s.instanced.join(', ')}`);
	console.log(`  目标：我方口径 ${range[0]} ~ ${range[1]}（aim ${U}），编辑器口径 < ${HARD_LIMIT}（aim ${I}）`);
	console.log('='.repeat(78));

	await MeshoptSimplifier.ready;
	const best = await search(srcPath, U, I, range, baseName);
	console.log(`  采用：scale=${best.scale.toFixed(3)}，error=${best.error.toExponential(2)}`);

	// 分配明细（用最终结果展示）
	const planRoot = best.doc.getRoot();
	const planUse = meshUseCounts(planRoot);
	console.log('\n  各 mesh 面数（源 → 目标，复用次数）：');
	for (const mesh of planRoot.listMeshes()) {
		const k = planUse.get(mesh) ?? 1;
		const srcMesh = srcDoc.getRoot().listMeshes().find((m) => m.getName() === mesh.getName());
		const srcT = srcMesh ? meshTris(srcMesh) : 0;
		const outT = meshTris(mesh);
		console.log(
			`    ${mesh.getName().padEnd(34, ' ')} ${String(srcT).padStart(7)} → ${String(outT).padStart(6)}  ×${k}${k > 1 ? '（复用，编辑器计 ' + outT * k + '）' : ''}`,
		);
	}

	if (existsSync(outPath)) {
		const bak = path.join(DIR, `${baseName}${OUT_SUFFIX}.bak.glb`);
		if (!existsSync(bak)) {
			copyFileSync(outPath, bak);
			console.log(`\n  已备份旧产物 → ${path.basename(bak)}`);
		} else {
			console.log(`\n  备份已存在（保留首次备份）→ ${path.basename(bak)}`);
		}
	}
	writeFileSync(outPath, await io.writeBinary(best.doc));

	// ------- 重新读取产物做校验 -------
	const outDoc = await io.read(outPath);
	const o = snapshot(outDoc.getRoot());
	o.sizeMB = statSync(outPath).size / 1048576;

	const checks = [];
	const check = (name, pass, detail) => checks.push({ name, pass, detail });
	check('我方口径 <= 30,000', o.tris <= HARD_LIMIT, `${o.tris}`);
	check('模拟编辑器口径 < 30,000', o.instTris < HARD_LIMIT, `${o.instTris}（余量 ${HARD_LIMIT - o.instTris}）`);
	check(`我方口径落在 ${range[0]} ~ ${range[1]}`, o.tris >= range[0] && o.tris <= range[1], `${o.tris}`);
	check('文件大小 <= 10MB', o.sizeMB <= 10, `${o.sizeMB.toFixed(3)} MB`);
	check('节点数量/层级/名称/变换完整', JSON.stringify(s.tree) === JSON.stringify(o.tree), `${o.nodeCount} 个节点`);
	check('材质与自发光完整', JSON.stringify(s.mats) === JSON.stringify(o.mats), `${o.matCount} 个材质`);
	check('贴图完整', JSON.stringify(s.texs) === JSON.stringify(o.texs), `${o.texCount} 张贴图`);

	const b = s.bounds;
	const sizeDev = Math.max(...[0, 1, 2].map((i) => Math.abs(b.size[i] - o.bounds.size[i]) / (b.size[i] || 1)));
	const centerShift = Math.max(...[0, 1, 2].map((i) => Math.abs(b.center[i] - o.bounds.center[i])));
	check('尺寸比例保持（偏差 < 1%）', sizeDev < 0.01, `偏差 ${(sizeDev * 100).toFixed(3)}%`);
	check('原点不偏移（< 0.001）', centerShift < 0.001, `偏移 ${round(centerShift, 5)}`);

	console.log(`\n  我方口径面数  ：${s.tris} → ${o.tris}`);
	console.log(`  编辑器口径面数：${s.instTris} → ${o.instTris}`);
	console.log(`  顶点数        ：${s.verts} → ${o.verts}`);
	console.log(`  导出          ：${outName}  ${o.sizeMB.toFixed(3)} MB`);
	console.log(`  边界框        ：X=${round(o.bounds.size[0], 3)}  Y=${round(o.bounds.size[1], 3)}  Z=${round(o.bounds.size[2], 3)}  中心=(${round(o.bounds.center[0], 4)}, ${round(o.bounds.center[1], 4)}, ${round(o.bounds.center[2], 4)})`);
	for (const c of checks) console.log(`  ${c.pass ? '[PASS]' : '[FAIL]'} ${c.name.padEnd(28, ' ')} ${c.detail}`);

	return {
		file: info.file,
		outName,
		ok: checks.every((c) => c.pass),
		before: s.tris,
		beforeInst: s.instTris,
		after: o.tris,
		afterInst: o.instTris,
		sizeMB: o.sizeMB,
		bounds: o.bounds.size,
	};
}

/* ---------------- 主流程 ---------------- */
const argv = process.argv.slice(2);
const opts = {};
const args = [];
for (const a of argv) {
	if (a.startsWith('--u=')) opts.u = Number(a.slice(4));
	else if (a.startsWith('--i=')) opts.i = Number(a.slice(4));
	else if (a.startsWith('--range=')) opts.range = a.slice(8).split(':').map(Number);
	else args.push(a);
}

const allFiles = readdirSync(DIR).filter(
	(f) => f.toLowerCase().endsWith('.glb') && !f.toLowerCase().endsWith(`${OUT_SUFFIX}.glb`) && !f.toLowerCase().includes('.bak'),
);
console.log('扫描目录：', DIR);
const infos = [];
for (const f of allFiles) {
	const full = path.join(DIR, f);
	try {
		const doc = await io.read(full);
		const root = doc.getRoot();
		infos.push({ file: f, size: statSync(full).size, tris: totalTris(root), instTris: instanceTris(root) });
	} catch (e) {
		console.warn(`  ! 无法读取 ${f}：${e.message}`);
	}
}
for (const i of infos) {
	const done = existsSync(path.join(DIR, `${path.basename(i.file, '.glb')}${OUT_SUFFIX}.glb`));
	const over = i.tris > HARD_LIMIT;
	const overInst = i.instTris > HARD_LIMIT;
	const flag = overInst ? '超标（含实例口径）' : over ? '超标' : done ? '已有产物' : '未超标';
	console.log(
		`  - ${i.file.padEnd(26)} ${(i.size / 1048576).toFixed(2).padStart(6)} MB  我方 ${String(i.tris).padStart(7)} · 编辑器 ${String(i.instTris).padStart(7)}   [${flag}]`,
	);
}

const targets = args.length > 0 ? infos.filter((i) => args.includes(i.file)) : infos.filter((i) => i.tris > HARD_LIMIT && !existsSync(path.join(DIR, `${path.basename(i.file, '.glb')}${OUT_SUFFIX}.glb`)));
if (targets.length === 0) {
	console.log('\n没有需要处理的文件。');
	process.exit(0);
}
console.log(`\n待处理 ${targets.length} 个文件：${targets.map((t) => t.file).join(', ')}`);

const results = [];
for (const info of targets) {
	try {
		results.push(await processFile(info, opts));
	} catch (e) {
		console.error(`\n[ERROR] ${info.file} 处理失败：${e.stack || e.message}`);
		results.push({ file: info.file, ok: false, error: e.message });
	}
}

/* ---------------- 汇总 ---------------- */
const line = '─'.repeat(108);
const skipped = infos.filter((i) => !targets.includes(i));
console.log(`\n${line}`);
console.log('  批量减面汇总（重新核对两种口径）');
console.log(line);
console.log(
	`  ${'文件'.padEnd(24)} ${'原(我方)'.padStart(9)} ${'原(编辑器)'.padStart(10)} ${'新(我方)'.padStart(9)} ${'新(编辑器)'.padStart(10)} ${'导出大小'.padStart(10)}   边界框 X/Y/Z              状态`,
);
for (const r of results) {
	if (r.error) {
		console.log(`  ${r.file.padEnd(24)} ${'失败'}`);
		continue;
	}
	const bb = `X=${round(r.bounds[0], 3)} Y=${round(r.bounds[1], 3)} Z=${round(r.bounds[2], 3)}`;
	console.log(
		`  ${r.file.padEnd(24)} ${String(r.before).padStart(9)} ${String(r.beforeInst).padStart(10)} ${String(r.after).padStart(9)} ${String(r.afterInst).padStart(10)} ${(r.sizeMB.toFixed(3) + ' MB').padStart(10)}   ${bb.padEnd(26)} ${r.ok ? '达标' : '未达标'}`,
	);
}
for (const i of skipped) {
	const checkDocOut = `${path.basename(i.file, '.glb')}${OUT_SUFFIX}.glb`;
	const outPath = path.join(DIR, checkDocOut);
	let oTris = '-', oInst = '-', status = i.tris <= HARD_LIMIT ? '未超标' : '未处理';
	if (existsSync(outPath)) {
		const d = await io.read(outPath);
		oTris = totalTris(d.getRoot());
		oInst = instanceTris(d.getRoot());
		status = oInst < HARD_LIMIT ? '已有产物（双口径达标）' : '已有产物（编辑器口径超标）';
	}
	console.log(
		`  ${i.file.padEnd(24)} ${String(i.tris).padStart(9)} ${String(i.instTris).padStart(10)} ${String(oTris).padStart(9)} ${String(oInst).padStart(10)} ${'-'.padStart(10)}   ${'-'.padEnd(26)} ${status}`,
	);
}
console.log(line);
const allOk = results.every((r) => r.ok);
console.log(allOk ? '  结果：全部文件双口径校验通过，可用于「造世界编辑器」上传。\n' : '  结果：存在未达标项，请检查上方 [FAIL]。\n');
process.exitCode = allOk ? 0 : 1;
