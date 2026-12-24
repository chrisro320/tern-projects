import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { pathToFileURL } from "node:url";

function finish(payload) {
	fs.writeSync(1, JSON.stringify(payload) + "\n");
	process.exit(0);
}

function parseArgs(argv) {
	const out = {};
	for (let i = 0; i < argv.length; i += 2) {
		const key = argv[i];
		if (!key || !key.startsWith("--")) return null;
		out[key.slice(2)] = argv[i + 1];
	}
	return out;
}

function sessionManagerModule(args) {
	if (args["omp-module"] && fs.existsSync(args["omp-module"])) return path.resolve(args["omp-module"]);
	if (process.env.OMP_SESSION_MANAGER_MODULE && fs.existsSync(process.env.OMP_SESSION_MANAGER_MODULE)) {
		return path.resolve(process.env.OMP_SESSION_MANAGER_MODULE);
	}
	const ompBin = args["omp-bin"] || process.env.OMP_BIN;
	if (ompBin && fs.existsSync(ompBin)) {
		try {
			const real = fs.realpathSync(ompBin);
			const candidate = path.resolve(
				path.dirname(real),
				"..",
				"runtime",
				"node_modules",
				"@oh-my-pi",
				"pi-coding-agent",
				"src",
				"session",
				"session-manager.ts",
			);
			if (fs.existsSync(candidate)) return candidate;
		} catch {}
	}
	const releases = path.join(os.homedir(), ".bun", "install", "omp-releases");
	try {
		const dirs = fs.readdirSync(releases).sort().reverse();
		for (const dir of dirs) {
			const candidate = path.join(
				releases,
				dir,
				"runtime",
				"node_modules",
				"@oh-my-pi",
				"pi-coding-agent",
				"src",
				"session",
				"session-manager.ts",
			);
			if (fs.existsSync(candidate)) return candidate;
		}
	} catch {}
	return null;
}

function headerSessionId(sessionPath) {
	try {
		const fd = fs.openSync(sessionPath, "r");
		const buf = Buffer.alloc(65536);
		const read = fs.readSync(fd, buf, 0, buf.length, 0);
		fs.closeSync(fd);
		for (const line of buf.subarray(0, read).toString("utf8").split("\n")) {
			if (!line.trim()) continue;
			try {
				const j = JSON.parse(line);
				if (j && j.type === "session" && typeof j.id === "string" && j.id !== "") return j.id;
			} catch {}
		}
	} catch {}
	return null;
}

const args = parseArgs(process.argv.slice(2));
if (!args || !args.session || typeof args.title !== "string" || args.title.trim() === "") {
	finish({ ok: false, reason: "invalid_args", message: "Expected --session PATH --title NAME with a non-blank title and optional --cwd and --omp-bin." });
}
const sessionPath = path.resolve(args.session);
if (!fs.existsSync(sessionPath)) {
	finish({ ok: false, reason: "not_found", message: "OMP session file no longer exists on disk." });
}
const modPath = sessionManagerModule(args);
if (!modPath) {
	finish({ ok: false, reason: "omp_not_found", message: "Could not locate OMP's session-manager module next to the omp binary." });
}
const sessionId = headerSessionId(sessionPath);
if (!sessionId) {
	finish({ ok: false, reason: "invalid_session", message: "OMP session file has no readable session header." });
}
try {
	const storageMod = await import(pathToFileURL(path.resolve(path.dirname(modPath), "session-storage.ts")).href);
	const storage = new storageMod.FileSessionStorage();
	const release = storage.claimSession(sessionId, sessionPath);
	if (!release) {
		finish({ ok: false, reason: "in_use", message: "Another OMP process is using this session." });
	}
	if (typeof release === "function") {
		try { release(); } catch {}
	}
} catch (err) {
	const message = err && err.message ? String(err.message) : String(err);
	finish({ ok: false, reason: "in_use", message });
}
try {
	const mod = await import(pathToFileURL(modPath).href);
	const sm = mod.SessionManager;
	if (!sm || typeof sm.renameSessionTitle !== "function") {
		finish({ ok: false, reason: "api_unavailable", message: "Installed OMP does not expose SessionManager.renameSessionTitle." });
	}
	const result = await sm.renameSessionTitle(sessionPath, args.title, args.cwd ? { cwd: args.cwd } : undefined);
	if (typeof result === "string" && result !== "") {
		finish({ ok: true, title: result });
	}
	if (!fs.existsSync(sessionPath)) {
		finish({ ok: false, reason: "not_found", message: "OMP session file disappeared during rename." });
	}
	finish({ ok: false, reason: "in_use", message: "OMP could not acquire the session for rename." });
} catch (err) {
	const message = err && err.message ? String(err.message) : String(err);
	finish({ ok: false, reason: "error", message });
}
