import { execSync } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

process.chdir(fileURLToPath(new URL(".", import.meta.url)));

const stamp = "node_modules/.oxmgr-dashboard";
const outputs = ["dist/index.html", "dist/assets/app.js", "dist/assets/app.css", "dist/favicon.svg"];

function filesIn(dir) {
  return readdirSync(dir, { recursive: true, withFileTypes: true })
    .filter(entry => entry.isFile())
    .map(entry => join(entry.parentPath, entry.name))
    .sort();
}

function digest(files) {
  const hash = createHash("sha256");
  for (const path of files) {
    const bytes = readFileSync(path);
    hash.update(JSON.stringify([path, bytes.length])).update(bytes);
  }
  return hash.digest("hex");
}

const [previousDeps, previousSources, previousOutput] = existsSync(stamp)
  ? readFileSync(stamp, "utf8").split("\n")
  : [];
const deps = [process.platform, process.arch, process.version, digest(["package.json", "package-lock.json"])].join(":");
const reinstall = process.argv.includes("--clean") || previousDeps !== deps ||
  !existsSync("node_modules/vite/package.json") || !existsSync("node_modules/typescript/package.json");

if (reinstall) {
  execSync("npm ci --include=dev --include=optional --no-audit --no-fund", { stdio: "inherit" });
}

const sources = digest([
  "prepare.mjs", "index.html", "tsconfig.json", "vite.config.ts",
  ...filesIn("src"), ...filesIn("public"),
]);

if (reinstall || sources !== previousSources || !outputs.every(existsSync) || digest(outputs) !== previousOutput) {
  execSync("npm run build", { stdio: "inherit" });
  writeFileSync(stamp, [deps, sources, digest(outputs)].join("\n"));
}
