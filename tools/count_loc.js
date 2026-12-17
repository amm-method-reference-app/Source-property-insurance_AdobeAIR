#!/usr/bin/env node
/**
 * Reproducible line counter. Usage: node tools/count_loc.js [--json] [--out file]
 *
 * Source (counted toward the size target):
 *   - src/**\/*.as except the generated src/pi/db/SchemaSql.as
 *   - the ActionScript inside <mx:Script> blocks of src/**\/*.mxml (lines between the opening and closing tag)
 *   - "test" = files under src/pi/test/, everything else is "app"
 * Markup (reported separately, not counted toward source): MXML lines outside <mx:Script>, src/*-app.xml
 * Separately reported, not source: sql/*.sql, the generated SchemaSql.as, tools/*.js, build/*.bat, scripts/*.ps1
 *
 * "physical" = every line. "code" = non-blank lines that are not comment-only.
 *   ActionScript/JS: comment-only means inside a block comment, or starting with //, /*, * or the closing marker.
 *   A line with code followed by a trailing comment counts as code.
 *   Markup: lines entirely inside <!-- --> are comments. SQL: lines starting with -- are comments.
 */
'use strict';
const fs = require('fs');
const path = require('path');

const ROOT = path.resolve(__dirname, '..');
const GENERATED = new Set(['src/pi/db/SchemaSql.as']);

function splitLines(text) {
  const lines = text.split(/\r?\n/);
  if (lines.length && lines[lines.length - 1] === '') lines.pop();
  return lines;
}

function countC(lines) {
  let inBlock = false;
  let code = 0;
  for (const raw of lines) {
    const t = raw.trim();
    if (inBlock) {
      if (t.includes('*/')) {
        inBlock = false;
        const after = t.slice(t.indexOf('*/') + 2).trim();
        if (after && !after.startsWith('//')) code++;
      }
      continue;
    }
    if (t === '' || t.startsWith('//')) continue;
    if (t.startsWith('/*')) {
      if (!t.includes('*/', 2)) inBlock = true;
      else {
        const after = t.slice(t.indexOf('*/', 2) + 2).trim();
        if (after && !after.startsWith('//')) code++;
      }
      continue;
    }
    if (t.startsWith('*')) continue;
    code++;
  }
  return { physical: lines.length, code };
}

function countMarkup(lines) {
  let inComment = false;
  let code = 0;
  for (const raw of lines) {
    let t = raw.trim();
    if (inComment) {
      if (!t.includes('-->')) continue;
      inComment = false;
      t = t.slice(t.indexOf('-->') + 3).trim();
    }
    while (t.startsWith('<!--')) {
      const end = t.indexOf('-->', 4);
      if (end < 0) { inComment = true; t = ''; break; }
      t = t.slice(end + 3).trim();
    }
    if (t !== '') code++;
  }
  return { physical: lines.length, code };
}

function countSql(lines) {
  return { physical: lines.length, code: lines.filter((l) => l.trim() !== '' && !l.trim().startsWith('--')).length };
}

/** Splits an MXML file into script lines (between <mx:Script> and </mx:Script>, CDATA markers excluded) and markup lines. */
function splitMxml(lines) {
  const script = [];
  const markup = [];
  let inScript = false;
  for (const raw of lines) {
    const t = raw.trim();
    if (!inScript && /<mx:Script\b/.test(t)) {
      markup.push(raw);
      if (!/<\/mx:Script>|\/>\s*$/.test(t)) inScript = true;
      continue;
    }
    if (inScript) {
      if (/<\/mx:Script>/.test(t)) { inScript = false; markup.push(raw); continue; }
      if (t === '<![CDATA[' || t === ']]>') continue;
      script.push(raw.replace('<![CDATA[', '').replace(']]>', ''));
      continue;
    }
    markup.push(raw);
  }
  return { script, markup };
}

function walk(dir, exts, out = []) {
  const p = path.join(ROOT, dir);
  if (!fs.existsSync(p)) return out;
  fs.readdirSync(p, { withFileTypes: true }).sort((a, b) => a.name.localeCompare(b.name)).forEach((e) => {
    const rel = path.posix.join(dir, e.name);
    if (e.isDirectory()) walk(rel, exts, out);
    else if (exts.some((x) => e.name.endsWith(x))) out.push(rel);
  });
  return out;
}

function main() {
  const rows = [];
  const read = (rel) => splitLines(fs.readFileSync(path.join(ROOT, rel), 'utf8'));
  const kindOf = (rel) => (rel.startsWith('src/pi/test/') ? 'test' : 'app');

  walk('src', ['.as']).forEach((rel) => {
    const kind = GENERATED.has(rel) ? 'generated' : kindOf(rel);
    rows.push({ file: rel, kind, ...countC(read(rel)) });
  });
  walk('src', ['.mxml']).forEach((rel) => {
    const parts = splitMxml(read(rel));
    rows.push({ file: rel + ' (script)', kind: kindOf(rel), ...countC(parts.script) });
    rows.push({ file: rel + ' (markup)', kind: 'markup', ...countMarkup(parts.markup) });
  });
  walk('src', ['-app.xml']).forEach((rel) => rows.push({ file: rel, kind: 'markup', ...countMarkup(read(rel)) }));
  walk('sql', ['.sql']).forEach((rel) => rows.push({ file: rel, kind: 'sql', ...countSql(read(rel)) }));
  walk('tools', ['.js']).forEach((rel) => rows.push({ file: rel, kind: 'tooling', ...countC(read(rel)) }));
  walk('build', ['.bat']).forEach((rel) => rows.push({
    file: rel, kind: 'tooling', physical: read(rel).length,
    code: read(rel).filter((l) => l.trim() !== '' && !/^\s*(rem\b|::)/i.test(l)).length
  }));
  walk('scripts', ['.ps1']).forEach((rel) => rows.push({
    file: rel, kind: 'tooling', physical: read(rel).length,
    code: read(rel).filter((l) => l.trim() !== '' && !l.trim().startsWith('#')).length
  }));

  const sum = (kind) => rows.filter((r) => r.kind === kind)
    .reduce((a, r) => ({ files: a.files + 1, physical: a.physical + r.physical, code: a.code + r.code }),
      { files: 0, physical: 0, code: 0 });
  const totals = {};
  ['app', 'test', 'markup', 'sql', 'generated', 'tooling'].forEach((k) => { totals[k] = sum(k); });
  totals.source = {
    files: totals.app.files + totals.test.files,
    physical: totals.app.physical + totals.test.physical,
    code: totals.app.code + totals.test.code
  };

  // Test declarations: add("name", function ...) calls in test files. A count of declarations, not of passes.
  let testDeclarations = 0;
  rows.filter((r) => r.kind === 'test' && r.file.endsWith('.as')).forEach((r) => {
    const t = fs.readFileSync(path.join(ROOT, r.file), 'utf8').replace(/\/\*[\s\S]*?\*\//g, '').replace(/\/\/.*$/gm, '');
    r.testDeclarations = (t.match(/\badd\(\s*"[^"]+"\s*,\s*function\b/g) || []).length;
    testDeclarations += r.testDeclarations;
  });
  const mxmlFiles = walk('src', ['.mxml']).length;
  const out = { measuredAt: new Date().toISOString(), method: 'tools/count_loc.js', totals, testDeclarations, mxmlFiles, files: rows };

  const outIdx = process.argv.indexOf('--out');
  if (outIdx > 0) {
    fs.writeFileSync(path.resolve(process.argv[outIdx + 1]), JSON.stringify(out, null, 2) + '\n', 'utf8');
    console.log(`wrote ${process.argv[outIdx + 1]}`);
  }
  if (process.argv.includes('--json')) {
    process.stdout.write(JSON.stringify(out, null, 2) + '\n');
    return;
  }
  const pad = (s, n) => String(s).padStart(n);
  console.log(`Measured ${out.measuredAt} by ${out.method}`);
  console.log('kind        files  physical      code');
  ['app', 'test', 'source', 'markup', 'sql', 'generated', 'tooling'].forEach((k) => {
    const t = totals[k];
    console.log(`${k.padEnd(11)} ${pad(t.files, 5)} ${pad(t.physical, 9)} ${pad(t.code, 9)}`);
  });
  console.log(`test declarations (add("...", function)): ${testDeclarations}; MXML files: ${mxmlFiles}`);
  console.log('(source = app + test ActionScript, including MXML script blocks; MXML entries count twice in "files", once per part)');
}

main();
