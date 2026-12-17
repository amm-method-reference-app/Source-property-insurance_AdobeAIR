#!/usr/bin/env node
// Builds docs/project-summary.html and docs/token-usage-and-time.html from recorded data only:
//   docs/loc-measurement.json   (tools/count_loc.js)
//   docs/static-check.json      (tools/static_check.js --out)
//   docs/execution-record.json  (hand-copied results of the only commands that really ran)
//   docs/usage-record.json      (hand-copied telemetry), and file times on disk.
// Anything not recorded is printed as "unavailable". No estimates.
'use strict';
const fs = require('fs');
const path = require('path');
const ROOT = path.resolve(__dirname, '..');
const readJson = (rel) => JSON.parse(fs.readFileSync(path.join(ROOT, rel), 'utf8').replace(/^﻿/, ''));
const loc = readJson('docs/loc-measurement.json');
const usage = readJson('docs/usage-record.json');
const sc = readJson('docs/static-check.json');
const exec = readJson('docs/execution-record.json');
const fmt = (n) => Number(n).toLocaleString('en-US');
const esc = (s) => String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
const t = loc.totals;
const testDecl = loc.testDeclarations;

const baseCss = `body{font-family:Arial,Helvetica,sans-serif;background:#e6e6e6;margin:0;padding:24px;color:#222}
.wrap{max-width:1000px;margin:0 auto}h1{margin:0 0 4px}h2{margin:0 0 10px;font-size:18px}
.card{background:#fff;border-radius:6px;padding:18px 22px;margin:16px 0;box-shadow:0 1px 3px rgba(0,0,0,.15)}
table{border-collapse:collapse;width:100%;font-size:14px}th,td{text-align:left;padding:6px 8px;border-bottom:1px solid #ddd}
th{background:#f3f3f3}td.n,th.n{text-align:right}.warn{background:#fff4d6;border-left:4px solid #c88a00;padding:10px 14px}
.bad{color:#a00;font-weight:bold}.muted{color:#666;font-size:13px}code{background:#f0f0f0;padding:1px 4px}`;

function page(title, body, bar) {
  return `<!DOCTYPE html>\n<html lang="en">\n<head>\n<meta charset="utf-8">\n<title>${esc(title)}</title>\n<style>${baseCss}\n.bar{background:${bar};color:#fff;padding:14px 22px;border-radius:6px}.bar h1{margin:0;font-size:24px}.bar .muted{color:#eee}a{color:#1b4f8a}</style>\n</head>\n<body>\n<div class="wrap">\n${body}\n</div>\n</body>\n</html>\n`;
}
const row = (k, a, p, c) => `<tr><td>${esc(k)}</td><td class="n">${fmt(a)}</td><td class="n">${fmt(p)}</td><td class="n">${fmt(c)}</td></tr>`;
const get = (k) => t[k] || { files: 0, physical: 0, code: 0 };

// ---- project summary ----
let rows = '';
Object.keys(t).forEach((k) => { const o = t[k]; rows += row(k, o.files, o.physical, o.code); });
const top = loc.files.slice().sort((a, b) => b.code - a.code).slice(0, 10)
  .map((f) => `<tr><td>${esc(f.file)}</td><td>${esc(f.kind)}</td><td class="n">${fmt(f.code)}</td></tr>`).join('\n');
const appPlusTest = get('app').code + get('test').code;
const range = appPlusTest >= 8500 && appPlusTest <= 11500 ? 'inside' : (appPlusTest < 8500 ? 'below' : 'above');
const execRows = exec.runs.map((r) => `<tr><td><code>${esc(r.command)}</code></td><td>${esc(r.result)}</td></tr>`).join('\n');

const summary = page('Project summary: property insurance on Adobe AIR', `
<div class="bar"><h1>Property insurance on Adobe AIR (ActionScript 3 + Flex MXML)</h1>
<div class="muted">Measured ${esc(loc.measuredAt)} by <code>${esc(loc.method)}</code></div></div>
<div class="card warn"><b>Status: source-complete, not run.</b> Nothing was compiled, packaged or executed. No test has run.
There is no Flex SDK, AIR SDK, Java or Flash runtime on the build machine. No application feature is "verified by execution".
Web search was unavailable; only one reference page was read, so era and version statements are unverified.</div>
<div class="card"><h2>Size (script output)</h2>
<table><tr><th>Kind</th><th class="n">Files</th><th class="n">Physical lines</th><th class="n">Code lines</th></tr>${rows}</table>
<p class="muted">"Code" excludes blank lines and comment-only lines. Test declarations found (regex count of <code>add("name", function</code>, not passes): ${fmt(testDecl)}.
Target: about 10,000 lines (reference range 8,500 to 11,500). Application plus test code is ${fmt(appPlusTest)}, which is ${range} that range.
Markup (MXML layout, app descriptor) and SQL are reported separately, as is the generated <code>SchemaSql.as</code>. Nothing was padded.</p></div>
<div class="card"><h2>Largest files by code lines</h2>
<table><tr><th>File</th><th>Kind</th><th class="n">Code lines</th></tr>${top}</table></div>
<div class="card"><h2>Verification states</h2>
<table><tr><th>State</th><th>What is in it</th></tr>
<tr><td>Verified by execution</td><td>Only these local Node commands ran (listed below). Nothing in the ActionScript or MXML application.</td></tr>
<tr><td>Statically checked</td><td>${fmt(sc.asFiles)} .as files, ${fmt(sc.mxmlFiles)} .mxml files, ${fmt(sc.schemaTables)} tables by <code>tools/static_check.js</code>:
${fmt(sc.errors)} errors, ${fmt(sc.warnings)} warnings. Heuristic cross-reference, not a compiler.</td></tr>
<tr><td>Not run</td><td>Every application feature, all ${fmt(testDecl)} declared tests, the seed, and the batch jobs. Nothing was compiled.</td></tr></table></div>
<div class="card"><h2>Commands that really ran</h2>
<table><tr><th>Command</th><th>Result</th></tr>${execRows}</table>
<p class="muted">${esc(exec.note)}</p></div>
<div class="card"><h2>Documents</h2><ul>
<li><a href="../README.md">README.md</a></li>
<li><a href="STATUS.md">STATUS.md</a> (feature status, unverified constructs)</li>
<li><a href="BRING-UP.md">BRING-UP.md</a> (install SDKs, build, create DB, seed, tests)</li>
<li><a href="OPERATIONS.md">OPERATIONS.md</a> (operations, troubleshooting, backup, acceptance)</li>
<li><a href="ARCHITECTURE.md">ARCHITECTURE.md</a> (layers, dependencies, network matrix, deviations)</li>
<li><a href="RESEARCH-NOTE.md">RESEARCH-NOTE.md</a></li>
<li><a href="LICENCE-ROUTES-REQUEST-DRAFT.md">LICENCE-ROUTES-REQUEST-DRAFT.md</a> (template, not sent)</li>
<li><a href="token-usage-and-time.html">token-usage-and-time.html</a></li></ul></div>`, '#1b4f8a');

// ---- token usage and time ----
const files = [];
(function walk(d) {
  fs.readdirSync(d, { withFileTypes: true }).forEach((e) => {
    const p = path.join(d, e.name);
    if (e.isDirectory()) { if (e.name !== 'node_modules') walk(p); } else files.push(fs.statSync(p));
  });
})(ROOT);
const first = new Date(Math.min(...files.map((s) => s.birthtimeMs))).toISOString();
const lastM = new Date(Math.max(...files.map((s) => s.mtimeMs))).toISOString();
const unavail = '<span class="bad">unavailable</span>';
const nv = (v) => (v === null || v === undefined ? unavail : fmt(v));

const tokens = page('Token usage and time', `
<div class="bar"><h1>Token usage and time</h1>
<div class="muted">Built from <code>docs/usage-record.json</code> and file timestamps by <code>tools/build_pages.js</code></div></div>
<div class="card warn"><b>Most figures are unavailable.</b> This session could not read total token counts, per-agent counts or phase timings.
They are shown as unavailable and are not estimated.</div>
<div class="card"><h2>Tokens</h2>
<table><tr><th>Measure</th><th class="n">Value</th></tr>
<tr><td>Total input tokens</td><td class="n">${nv(usage.totalInputTokens)}</td></tr>
<tr><td>Total output tokens</td><td class="n">${nv(usage.totalOutputTokens)}</td></tr>
<tr><td>Per-subagent tokens (six slice agents)</td><td class="n">${nv(usage.perAgentTokens)}</td></tr>
<tr><td>Context window in use (one reading)</td><td class="n">${usage.contextTokensInWindowAtReading === null ? unavail : fmt(usage.contextTokensInWindowAtReading) + ' of ' + fmt(usage.contextWindow) + ' (' + usage.percentOfWindow + '%)'}</td></tr></table>
<p class="muted">${esc(usage.caveat)} Source: ${esc(usage.source)}. Plan limits: ${esc(usage.planLimits)}.</p></div>
<div class="card"><h2>Time</h2>
<table><tr><th>Measure</th><th class="n">Value</th></tr>
<tr><td>Wall-clock per phase</td><td class="n">${nv(usage.wallClockPerPhase)}</td></tr>
<tr><td>Earliest project file creation time on disk</td><td class="n">${esc(first)}</td></tr>
<tr><td>Latest project file modification time on disk (before this page was written)</td><td class="n">${esc(lastM)}</td></tr>
<tr><td>Files counted for those two timestamps</td><td class="n">${fmt(files.length)}</td></tr></table>
<p class="muted">File times show when files existed on disk. They are not effort or compute time, and they include idle waiting.
The session was summarised once and the timestamps were not adjusted.</p></div>
<div class="card"><h2>Code produced (for scale, from the line counter)</h2>
<table><tr><th>Measure</th><th class="n">Value</th></tr>
<tr><td>Application code lines</td><td class="n">${fmt(get('app').code)}</td></tr>
<tr><td>Test code lines</td><td class="n">${fmt(get('test').code)}</td></tr>
<tr><td>Markup code lines</td><td class="n">${fmt(get('markup').code)}</td></tr></table>
<p class="muted">No tokens-per-line figure is given, because total tokens are unavailable.</p></div>
<p><a href="project-summary.html">Back to project summary</a></p>`, '#6a3d9a');

fs.writeFileSync(path.join(ROOT, 'docs/project-summary.html'), summary, 'utf8');
fs.writeFileSync(path.join(ROOT, 'docs/token-usage-and-time.html'), tokens, 'utf8');
console.log('wrote docs/project-summary.html and docs/token-usage-and-time.html');
