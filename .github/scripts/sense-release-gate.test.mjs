// sense-release-gate.mjs testleri: node --test .github/scripts/sense-release-gate.test.mjs (ağ yok; yalnız yerel kapı)
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import net from "node:net";
import { test } from "node:test";
import { builtInServers, FULL_JOBS, judge, MAC_JOB, mergedPull, previousVersion, probe, unexpectedPublic } from "./sense-release-gate.mjs";

const [DART, RUST] = FULL_JOBS;
const job = (name, conclusion, runner_id = 7) =>
  ({ name, status: "completed", conclusion, runner_id: conclusion === "skipped" ? null : runner_id, steps: runner_id ? [{}] : [] });
const noMac = job(MAC_JOB, "cancelled", 0);
/** Rust ve Dart alanı değişmiş, her işi yeşil bir koşu; `over` iş sonuçlarını değiştirir. */
const run = (over = {}, more = {}) => ({
  status: "completed", run_started_at: "2026-01-01T10:00:00Z", ...more,
  jobs: Object.values({
    changes: job("changed areas", "success"),
    bridge: job("generate-bridge / generate_bridge (x)", "success"),
    dart: job(DART, "success"), rust: job(RUST, "success"), mac: job(MAC_JOB, "success"),
    text: job(FULL_JOBS[2], "skipped"), wf: job(FULL_JOBS[3], "skipped"), scripts: job(FULL_JOBS[4], "skipped"),
    pr: job("PR kontrolu", "success"), ...over,
  }).filter(Boolean),
});
const later = { run_started_at: "2026-01-01T12:00:00Z" };
const prRed = job("PR kontrolu", "failure");

test("yeşil, kırmızı, süren ve hiç koşmamış denetim", () => {
  assert.deepEqual(judge([run()]), { state: "green", noMac: false, full: false });
  assert.equal(judge([run({ dart: job(DART, "failure"), pr: prRed })]).state, "red");
  assert.equal(judge([run(), run({}, { ...later, status: "in_progress" })]).state, "running");
  assert.equal(judge([]).state, "none");
});

test("Mac makinesi bulunamadı: geçer, ama yalnız Linux testleri yeşilse", () => {
  const v = judge([run({ mac: noMac, pr: prRed }, { conclusion: "cancelled" })]);
  assert.equal(v.state, "green");
  assert.equal(v.noMac, true);
  assert.equal(judge([run({ mac: noMac, rust: job(RUST, "failure"), pr: prRed })]).state, "red");
  assert.equal(judge([run({ mac: noMac, rust: job(RUST, "skipped"), pr: prRed })]).state, "red");
});

test("Mac'te gerçek hata ya da başlamış işin kesilmesi hoş görülmez", () => {
  assert.equal(judge([run({ mac: job(MAC_JOB, "failure"), pr: prRed })]).state, "red");
  assert.equal(judge([run({ mac: job(MAC_JOB, "cancelled"), pr: prRed })]).state, "red");
  // Önce gerçek hata, sonra makine bulunamadı: hata geçerli kalır.
  assert.equal(judge([run({ mac: job(MAC_JOB, "failure"), pr: prRed }), run({ mac: noMac, pr: prRed }, later)]).state, "red");
});

test("aynı commit'te en yeni gerçek sonuç geçerli", () => {
  const bad = run({ dart: job(DART, "failure"), pr: prRed });
  assert.equal(judge([bad, run({}, later)]).state, "green");
  assert.equal(judge([run(), { ...bad, ...later }]).state, "red");
  // Alanı dar ya da iptal edilmiş yeni koşu eski hatayı örtmez.
  assert.equal(judge([bad, run({ dart: job(DART, "skipped") }, later)]).state, "red");
  assert.equal(judge([bad, run({ dart: job(DART, "cancelled"), pr: prRed }, later)]).state, "red");
  // İptal edilen yeni koşu eski yeşili de bozmaz.
  assert.equal(judge([run(), run({ dart: job(DART, "cancelled"), pr: prRed }, later)]).state, "green");
});

test("yarıda kesilen koşu kanıt sayılmaz", () => {
  assert.equal(judge([run({ dart: job(DART, "cancelled"), pr: prRed })]).state, "red");
  assert.equal(judge([run({ dart: job(DART, "skipped"), rust: job(RUST, "skipped"), mac: job(MAC_JOB, "skipped") })]).state, "red");
  assert.equal(judge([run({ changes: job("changed areas", "cancelled", 0), pr: prRed })]).state, "red");
  assert.equal(judge([run({ pr: null })]).state, "red");
});

test("tam koşu: hiçbir alan atlanmamış", () => {
  const all = { text: job(FULL_JOBS[2], "success"), wf: job(FULL_JOBS[3], "success"), scripts: job(FULL_JOBS[4], "success") };
  assert.equal(judge([run(all)]).full, true);
  assert.equal(judge([run({ ...all, mac: noMac, pr: prRed })]).full, true);
  assert.equal(judge([run({ ...all, wf: job(FULL_JOBS[3], "skipped") })]).full, false);
});

test("iş adları sense-pr.yml ile aynı", () => {
  const yml = readFileSync(".github/workflows/sense-pr.yml", "utf8").replaceAll("\r\n", "\n");
  for (const n of [...FULL_JOBS, MAC_JOB, "changed areas", "PR kontrolu"]) assert.ok(yml.includes(`\n    name: ${n}\n`), n);
});

test("squash birleştirmede PR ucu bulunur", () => {
  const pr = (number, over) => ({ number, merged_at: "x", base: { ref: "master" }, merge_commit_sha: "m", head: { sha: "h" }, ...over });
  assert.equal(mergedPull([pr(1, { merge_commit_sha: "z" }), pr(2)], "m").number, 2);
  assert.equal(mergedPull([pr(1, { merged_at: null }), pr(2, { base: { ref: "dal" } })], "m"), undefined);
});

test("önceki sürüm ve herkese açık eski sürüm", () => {
  const tags = ["v1", "v9", "v14", "v20", "v21", "v22", "1.5.3", "v1.2", "v24.1.0"];
  assert.equal(previousVersion(tags, 22), 21);
  assert.equal(previousVersion(tags), 22);
  assert.equal(previousVersion([]), undefined);
  const rel = (tag_name, draft = false) => ({ tag_name, draft });
  assert.deepEqual(unexpectedPublic([rel("v22", true), rel("v14"), rel("v13", true)], "v22", tags), ["v14"]);
  assert.deepEqual(unexpectedPublic([rel("v22"), rel("v21")], "v22", tags), []);
});

test("gömülecek adres: değişken, yoksa koddaki varsayılan", () => {
  const source = readFileSync("src/sense/server.rs", "utf8");
  const [id, relay] = builtInServers(source, { SENSE_RENDEZVOUS_SERVER: "", SENSE_RELAY_SERVER: "" });
  assert.ok(id.fromDefault && id.host.includes("."));
  assert.deepEqual([id.port, relay.host, relay.port], [21116, id.host, 21117]);
  const own = builtInServers(source, { SENSE_RENDEZVOUS_SERVER: "id.example", SENSE_RELAY_SERVER: "relay.example:5000" });
  assert.deepEqual(own.map((s) => [s.host, s.port, s.fromDefault]), [["id.example", 21116, false], ["relay.example", 5000, false]]);
  assert.throws(() => builtInServers("", {}));
  assert.throws(() => builtInServers(source, { SENSE_RENDEZVOUS_SERVER: " " }));
});

test("erişim denemesi: açık kapı, kapalı kapı, çözülmeyen ad", async () => {
  const srv = net.createServer((s) => s.destroy()).listen(0, "127.0.0.1");
  await new Promise((r) => srv.once("listening", r));
  const { port } = srv.address();
  const once = { tries: 1, timeoutMs: 3000 };
  assert.equal(await probe({ host: "127.0.0.1", port }, once), "");
  await new Promise((r) => srv.close(r));
  assert.match(await probe({ host: "127.0.0.1", port }, once), /bağlantısı kurulamadı/);
  assert.match(await probe({ host: "yok.invalid", port }, once), /çözülemedi/);
});
