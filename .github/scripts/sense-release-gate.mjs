// Sense Remote: etiket (yayın) derlemesinin ön ve son denetimleri. Yalnız okur; hiçbir şeyi değiştirmez.
//
//   node sense-release-gate.mjs pr-check <commit>     etiketlenen kodun PR denetimi yeşil mi
//   node sense-release-gate.mjs server                gömülecek ID / aktarma adresi yanıt veriyor mu
//   node sense-release-gate.mjs public-releases <v>   herkese açık sürümler içinde eskisi kalmış mı
//
// pr-check kuralı: önceki v<n> etiketinden bu commit'e kadar master'a giren HER birleştirmenin
// PR'ı, birleşen SON commit'inde yeşil olmalı. Squash birleştirmede master commit'i ile PR ucu
// farklıdır; koşular bu yüzden PR'ın ucunda aranır. Aynı commit'in bütün koşuları birlikte okunur ve
// her iş için EN YENİ gerçek sonuç (başarı / hata) geçerlidir: iptal edilen ya da alanı dar bir
// koşu, önceki hatayı örtmez.
// Tek hoşgörü: "rust check (macos)" hiç makine bulamadıysa uyarıyla geçilir. Aynı kodu etiket
// derlemesinin macOS işi derleyip sınar ve taslak sürüm o iş yeşil olmadan oluşmaz.
// Çıkış yolu: kırmızı birleşip sonradan düzelen ya da PR'sız giren kod için etiketin kendisinde
// bütün alanlarla koşu (aşağıdaki FULL_HINT); o koşu yeşilse tek tek PR'lara bakılmaz.
import { execFileSync } from "node:child_process";
import { lookup } from "node:dns/promises";
import { readFileSync } from "node:fs";
import net from "node:net";
import { pathToFileURL } from "node:url";

export const MAC_JOB = "rust check (macos)";
const RUST_JOB = "rust tests (linux)";
const DART_JOB = "dart tests (linux)";
const CHANGES_JOB = "changed areas";
const RESULT_JOB = "PR kontrolu";
/** Tam koşuda atlanmadan geçmesi gereken işler (sense-pr.yml iş adları). */
export const FULL_JOBS = [DART_JOB, RUST_JOB, "text gates (characters, contrast)", "workflow lint", "signing scripts (linux)"];

const real = (c) => c !== "skipped" && c !== "cancelled";
const noRunner = (job) => !job.runner_id && !(job.steps?.length > 0);

/**
 * Bir commit'in sense-pr.yml koşularından tek sonuç.
 * runs: [{ status, run_started_at, jobs: [{ name, status, conclusion, runner_id, steps }] }]
 * state: none | running | red | green; full: bütün alanlar koştu; noMac: Mac makinesi bulunamadı.
 */
export function judge(runs) {
  if (runs.length === 0) return { state: "none", reason: "PR denetimi koşusu yok" };
  if (runs.some((r) => r.status !== "completed")) return { state: "running", reason: "PR denetimi sürüyor" };
  const sorted = [...runs].sort((a, b) => (a.run_started_at < b.run_started_at ? 1 : -1));
  const byName = new Map();
  for (const run of sorted) {
    for (const job of run.jobs) byName.set(job.name, [...(byName.get(job.name) ?? []), job]);
  }
  const result = new Map();
  for (const [name, jobs] of byName) {
    result.set(name, (jobs.find((j) => real(j.conclusion)) ?? jobs.find((j) => j.conclusion === "cancelled") ?? jobs[0]));
  }
  const ok = (name) => result.get(name)?.conclusion === "success";
  const red = (reason) => ({ state: "red", reason });

  if (!ok(CHANGES_JOB) || !result.has(RESULT_JOB)) return red("PR denetimi tamamlanmamış");
  let noMac = false;
  for (const [name, job] of result) {
    if (name === RESULT_JOB || job.conclusion === "success" || job.conclusion === "skipped") continue;
    // Makine bulunamadı: iş hiç başlamadı (koşucu yok, adım yok). Gerçek bir Mac hatası buraya girmez.
    if (name === MAC_JOB && job.conclusion === "cancelled" && noRunner(job)) noMac = true;
    else return red(`"${name}" yeşil değil (${job.conclusion})`);
  }
  // Yarıda kesilen koşuda bağlı işler "atlandı" görünebilir; atlanma tek başına kanıt sayılmaz.
  if (noMac && !ok(RUST_JOB)) return red(`"${RUST_JOB}" koşmamış`);
  const bridge = [...result].some(([n, j]) => n.startsWith("generate-bridge / ") && j.conclusion === "success");
  if (bridge && !ok(RUST_JOB) && !ok(DART_JOB)) return red("Dart ve Rust testleri koşmamış");
  return { state: "green", noMac, full: FULL_JOBS.every(ok) };
}

/** Commit'i master'a getiren PR (squash, birleştirme commit'i ya da rebase). */
export function mergedPull(pulls, sha, branch = "master") {
  const merged = pulls.filter((p) => p.merged_at && p.base.ref === branch);
  return merged.find((p) => p.merge_commit_sha === sha) ?? merged[0];
}

/** Etiket numaraları içinde n'den küçük en büyüğü. */
export function previousVersion(tags, n = Infinity) {
  const all = tags.map((t) => /^v([1-9]\d*)$/.exec(t)?.[1]).filter(Boolean).map(Number);
  const older = all.filter((v) => v < n);
  return older.length ? Math.max(...older) : undefined;
}

/** Herkese açık olup ne bu sürüm ne de bir önceki sürüm olanlar. */
export function unexpectedPublic(releases, tag, tags) {
  const prev = previousVersion(tags, Number(tag.slice(1)));
  return releases.filter((r) => !r.draft).map((r) => r.tag_name).filter((t) => t !== tag && t !== `v${prev}`);
}

/** Derlemenin gömeceği adresler: src/sense/server.rs ile aynı kural (değişken boşsa koddaki varsayılan). */
export function builtInServers(source, env) {
  const m = /option_env!\("SENSE_RENDEZVOUS_SERVER"\),\s*"([^"]+)"/.exec(source);
  const relaySame = /option_env!\("SENSE_RELAY_SERVER"\),\s*RENDEZVOUS_SERVER\)/.test(source);
  if (!m || !relaySame) throw new Error("src/sense/server.rs içindeki varsayılan adres okunamadı; bu denetim güncellenmeli.");
  const id = env.SENSE_RENDEZVOUS_SERVER || m[1];
  const relay = env.SENSE_RELAY_SERVER || id;
  const at = (value, port) => {
    const p = /^([^:\s]+)(?::(\d{1,5}))?$/.exec(value);
    if (!p) throw new Error("Sunucu adresi ad ya da ad:kapı biçiminde değil.");
    return { host: p[1], port: Number(p[2] ?? port) };
  };
  return [
    { name: "ID sunucusu", variable: "SENSE_RENDEZVOUS_SERVER", fromDefault: !env.SENSE_RENDEZVOUS_SERVER, ...at(id, 21116) },
    { name: "Aktarma sunucusu", variable: "SENSE_RELAY_SERVER", fromDefault: !env.SENSE_RELAY_SERVER, ...at(relay, 21117) },
  ];
}

/** Boş dize: erişildi; yoksa kısa neden. Kısa ağ kesintisi yayını durdurmasın diye yeniden dener. */
export async function probe({ host, port }, { tries = 6, waitMs = 10_000, timeoutMs = 8_000 } = {}) {
  let reason = "";
  for (let i = 0; i < tries; i++) {
    if (i > 0) await new Promise((r) => setTimeout(r, waitMs));
    try {
      await lookup(host);
    } catch {
      reason = "ad çözülemedi (DNS)";
      continue;
    }
    reason = await new Promise((resolve) => {
      const s = net.connect({ host, port });
      const end = (r) => { s.destroy(); resolve(r); };
      s.setTimeout(timeoutMs, () => end(`TCP ${port} yanıt vermedi`));
      s.once("connect", () => end(""));
      s.once("error", (e) => end(`TCP ${port} bağlantısı kurulamadı (${e.code})`));
    });
    if (!reason) return "";
  }
  return reason;
}

// ——— Komutlar ———

const run = (cmd, args) => execFileSync(cmd, args, { encoding: "utf8", maxBuffer: 64 * 1024 * 1024 }).trim();
const api = (path) => JSON.parse(run("gh", ["api", path]));
const lines = (text) => text.split("\n").map((l) => l.trim()).filter(Boolean);
const warn = (title, text) => console.log(`::warning title=${title}::${text}`);
function fail(title, text) {
  console.log(`::error title=${title}::${text}`);
  process.exitCode = 1;
}

function runsOf(repo, sha) {
  const { workflow_runs: runs } = api(`repos/${repo}/actions/workflows/sense-pr.yml/runs?head_sha=${sha}&per_page=100`);
  return runs.map((r) => ({ ...r, jobs: api(`repos/${repo}/actions/runs/${r.id}/jobs?filter=latest&per_page=100`).jobs }));
}

function prCheck(repo, commit) {
  const sha = run("git", ["rev-parse", `${commit}^{commit}`]);
  const ref = process.env.GITHUB_REF_NAME || "<etiket>";
  const hint = `Düzeltme: denetimi yeşile getirin ya da bütün alanları etiketin kendisinde koşturun (gh workflow run sense-pr.yml --ref ${ref} -f tam=true); yeşil olunca bu koşuyu yeniden başlatın (gh run rerun <id> --failed).`;
  const macNote = "Mac denetimi makine bulamamış; aynı kodu bu koşunun macOS işi sınar, o iş yeşil olmadan taslak oluşmaz.";

  const own = judge(runsOf(repo, sha));
  if (own.state === "red" || own.state === "running") {
    return fail("Etiketlenen kod yeşil değil", `${sha.slice(0, 9)}: ${own.reason}. ${hint}`);
  }
  if (own.state === "green" && own.full) {
    if (own.noMac) warn("Mac denetimi koşmadı", macNote);
    console.log(`Etiketlenen commit'te bütün alanlar yeşil: ${sha}`);
    return;
  }
  const prev = previousVersion(lines(run("git", ["tag", "--merged", `${sha}^`])));
  const range = prev ? [`v${prev}..${sha}`] : ["-1", sha];
  const commits = lines(run("git", ["rev-list", "--first-parent", ...range]));
  console.log(`Denetlenen aralık: ${prev ? `v${prev}` : "(önceki etiket yok)"} .. ${sha.slice(0, 9)}, ${commits.length} birleştirme`);
  for (const c of commits) {
    const pr = mergedPull(api(`repos/${repo}/commits/${c}/pulls`), c);
    const v = pr ? judge(runsOf(repo, pr.head.sha)) : { state: "none", reason: "PR'sız commit" };
    const name = pr ? `PR #${pr.number}` : c.slice(0, 9);
    if (v.state !== "green") fail("PR denetimi yeşil değil", `${name}: ${v.reason}. ${hint}`);
    else if (v.noMac) warn("Mac denetimi koşmadı", `${name}: ${macNote}`);
    else console.log(`${name}: yeşil`);
  }
}

async function server() {
  for (const s of builtInServers(readFileSync("src/sense/server.rs", "utf8"), process.env)) {
    const reason = await probe(s);
    const source = s.fromDefault ? `${s.variable} boş, koddaki varsayılan kullanılıyor` : `${s.variable} değişkeni`;
    if (reason) fail(`${s.name} yanıt vermiyor`, `${reason}; adresin kaynağı: ${source}. Bu adresle derlenen istemci bağlantı kuramaz.`);
    else console.log(`${s.name}: yanıt veriyor (kapı ${s.port}; ${source}).`);
  }
}

function publicReleases(repo, tag) {
  if (!/^v[1-9]\d*$/.test(tag)) throw new Error("etiket v<n> olmalı");
  const extra = unexpectedPublic(api(`repos/${repo}/releases?per_page=100`), tag, lines(run("git", ["tag"])));
  if (extra.length) {
    fail("Eski sürüm herkese açık", `${extra.join(", ")} GitHub'da yayında. Taslağa çekin: gh release edit <etiket> --draft. (Yeni taslak oluştu; bu denetim onu etkilemez.)`);
  } else console.log("Herkese açık eski sürüm yok.");
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [cmd, arg] = process.argv.slice(2);
  const repo = process.env.GITHUB_REPOSITORY;
  if (cmd === "pr-check" && arg && repo) prCheck(repo, arg);
  else if (cmd === "server") await server();
  else if (cmd === "public-releases" && arg && repo) publicReleases(repo, arg);
  else {
    console.error("kullanım: pr-check <commit> | server | public-releases <etiket> (GITHUB_REPOSITORY gerekli)");
    process.exitCode = 2;
  }
}
