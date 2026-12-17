#!/usr/bin/env node
/**
 * Heuristic static cross-reference check for the ActionScript 3 / MXML sources. It is NOT a compiler.
 * Usage: node tools/static_check.js [--out file.json]
 *
 * What it checks (errors fail the run, warnings are listed):
 *   1. One class per .as file, class name = file name, package = folder path.
 *   2. Calls `Known.method(...)` on project classes: the method exists, is static, and the argument count fits.
 *      `Known.NAME` references: the static member exists.
 *   3. Calls on `db.` (Database) and `ctx.` (Context) use existing public members.
 *   4. `import pi.x.Y;` points to an existing class; classes from another package are imported when used.
 *   5. SQL in string literals: tables exist in sql/schema.sql; INSERT/UPDATE columns exist; `alias.column` exists;
 *      for a single-table statement every bare identifier is a column; named :params match the keys of an object literal
 *      passed as the next argument.
 *   6. Test suites: extend TestCase, define register(); every test class is listed in a Suites*.as; no duplicate test names.
 *   7. MXML: balanced tags, unique ids, local `ui:` components exist, handler functions are defined, script blocks get checks 2-5.
 *   8. Identifiers that are reserved words in AS3 used as variable or parameter names; duplicate `var` in one function (warning).
 * What it cannot check: types, inheritance rules, SDK class and property names (flash.*, mx.*), MXML component properties,
 * binding expressions, runtime behaviour. Those remain unverified until a real compile.
 */
'use strict';
const fs = require('fs');
const path = require('path');

const ROOT = path.resolve(__dirname, '..');
const errors = [];
const warnings = [];
const err = (f, line, m) => errors.push(`${f}:${line}: ${m}`);
const warn = (f, line, m) => warnings.push(`${f}:${line}: ${m}`);

function walk(dir, exts, out = []) {
  const p = path.join(ROOT, dir);
  if (!fs.existsSync(p)) return out;
  fs.readdirSync(p, { withFileTypes: true }).forEach((e) => {
    const rel = path.posix.join(dir, e.name);
    if (e.isDirectory()) walk(rel, exts, out);
    else if (exts.some((x) => e.name.endsWith(x))) out.push(rel);
  });
  return out.sort();
}
const read = (rel) => fs.readFileSync(path.join(ROOT, rel), 'utf8').replace(/^﻿/, '');

/** Blanks out comments (keeps newlines and string literals) so offsets and line numbers stay valid. */
function stripComments(src) {
  let out = '';
  let i = 0;
  const n = src.length;
  let prevSig = '';
  while (i < n) {
    const c = src[i];
    const d = src[i + 1];
    if (c === '/' && d === '/') {
      while (i < n && src[i] !== '\n') { out += ' '; i++; }
      continue;
    }
    if (c === '/' && d === '*') {
      while (i < n && !(src[i] === '*' && src[i + 1] === '/')) { out += src[i] === '\n' ? '\n' : ' '; i++; }
      out += '  ';
      i += 2;
      continue;
    }
    if (c === '"' || c === "'") {
      let j = i + 1;
      while (j < n && src[j] !== c) { if (src[j] === '\\') j++; j++; }
      out += src.slice(i, j + 1);
      i = j + 1;
      prevSig = c;
      continue;
    }
    if (c === '/' && /[(,=:\[!&|?{};]/.test(prevSig || ';')) {
      // regular-expression literal: copy it but replace quote characters inside so later string scans are not confused
      let j = i + 1;
      let inClass = false;
      while (j < n && src[j] !== '\n') {
        if (src[j] === '\\') { j += 2; continue; }
        if (src[j] === '[') inClass = true;
        else if (src[j] === ']') inClass = false;
        else if (src[j] === '/' && !inClass) break;
        j++;
      }
      out += src.slice(i, j + 1).replace(/["']/g, '_');
      i = j + 1;
      while (i < n && /[gimsx]/.test(src[i])) { out += src[i]; i++; }
      prevSig = ')';
      continue;
    }
    out += c;
    if (!/\s/.test(c)) prevSig = c;
    i++;
  }
  return out;
}

const lineOf = (text, idx) => text.slice(0, idx).split('\n').length;

/** Returns the index of the matching close for the open bracket at `open`, skipping string literals. */
function matchClose(text, open) {
  const pairs = { '(': ')', '[': ']', '{': '}' };
  const o = text[open];
  const c = pairs[o];
  let depth = 0;
  for (let i = open; i < text.length; i++) {
    const ch = text[i];
    if (ch === '"' || ch === "'") {
      i++;
      while (i < text.length && text[i] !== ch) { if (text[i] === '\\') i++; i++; }
      continue;
    }
    if (ch === o) depth++;
    else if (ch === c) { depth--; if (depth === 0) return i; }
  }
  return -1;
}

/** Splits at top-level commas. */
function splitTop(text) {
  const parts = [];
  let depth = 0;
  let start = 0;
  for (let i = 0; i < text.length; i++) {
    const ch = text[i];
    if (ch === '"' || ch === "'") {
      i++;
      while (i < text.length && text[i] !== ch) { if (text[i] === '\\') i++; i++; }
      continue;
    }
    if ('([{'.includes(ch)) depth++;
    else if (')]}'.includes(ch)) depth--;
    else if (ch === ',' && depth === 0) { parts.push(text.slice(start, i)); start = i + 1; }
  }
  const last = text.slice(start);
  if (last.trim() !== '' || parts.length > 0) parts.push(last);
  return parts;
}

// ---------------------------------------------------------------- schema
const schema = {};
(function loadSchema() {
  const sql = read('sql/schema.sql').replace(/--.*$/gm, '');
  const re = /CREATE TABLE (\w+)\s*\(([\s\S]*?)\n\);/g;
  let m;
  while ((m = re.exec(sql))) {
    const cols = new Set();
    splitTop(m[2]).forEach((part) => {
      const t = part.trim();
      const w = t.match(/^(\w+)/);
      if (w && !/^(PRIMARY|UNIQUE|FOREIGN|CHECK|CONSTRAINT)$/i.test(w[1])) cols.add(w[1]);
    });
    schema[m[1]] = cols;
  }
})();

// ---------------------------------------------------------------- class model
const RESERVED = new Set(['namespace', 'include', 'use', 'in', 'is', 'as', 'package', 'default', 'native', 'final', 'override',
  'dynamic', 'internal', 'to', 'each', 'with', 'delete', 'new', 'class', 'interface', 'function', 'var', 'const', 'null', 'true',
  'false', 'this', 'super', 'switch', 'case', 'catch', 'try', 'throw', 'return', 'if', 'else', 'for', 'while', 'do', 'break',
  'continue', 'import', 'extends', 'implements', 'typeof', 'void', 'instanceof', 'static', 'public', 'private', 'protected', 'get', 'set']);
const NOT_RESERVED_NAMES = new Set(['get', 'set', 'each']); // legal as member names in practice; flagged only as variables below

const classes = {}; // name -> {pkg, file, statics:{name:{kind, min, max}}, members:{...}, extends}
const asFiles = walk('src', ['.as']);
const mxmlFiles = walk('src', ['.mxml']);

function parseParams(paramText) {
  const ps = splitTop(paramText).map((s) => s.trim()).filter((s) => s !== '');
  let min = 0;
  let max = 0;
  ps.forEach((p) => {
    if (p.startsWith('...')) { max = Infinity; return; }
    max++;
    if (!p.includes('=')) min++;
  });
  return { min, max, names: ps.map((p) => p.replace(/^\.\.\./, '').split(/[:=]/)[0].trim()) };
}

function parseClass(rel) {
  const raw = read(rel);
  const src = stripComments(raw);
  const base = path.posix.basename(rel, '.as');
  const pkgM = src.match(/\bpackage\s+([\w.]*)\s*\{/);
  const pkg = pkgM ? pkgM[1] : '';
  const expectedPkg = path.posix.dirname(rel).replace(/^src\/?/, '').replace(/\//g, '.');
  if (pkg !== expectedPkg) err(rel, 1, `package "${pkg}" does not match folder "${expectedPkg}"`);
  const clsRe = /\b(?:public\s+)?(?:final\s+|dynamic\s+)*class\s+(\w+)(?:\s+extends\s+([\w.]+))?/g;
  const found = [];
  let m;
  while ((m = clsRe.exec(src))) found.push({ name: m[1], ext: m[2], idx: m.index });
  if (found.length !== 1) err(rel, 1, `expected exactly one class, found ${found.length}`);
  else if (found[0].name !== base) err(rel, lineOf(src, found[0].idx), `class ${found[0].name} does not match file name ${base}`);
  const info = { name: base, pkg, file: rel, statics: {}, inst: {}, ext: found[0] ? found[0].ext : null, src, raw };
  const fnRe = /\b((?:public|protected|private|internal)\s+)?(override\s+)?(static\s+)?function\s+(get\s+|set\s+)?(\w+)\s*\(/g;
  while ((m = fnRe.exec(src))) {
    const open = m.index + m[0].length - 1;
    const close = matchClose(src, open);
    if (close < 0) continue;
    const p = parseParams(src.slice(open + 1, close));
    const name = m[5];
    const priv = !!m[1] && /private/.test(m[1]);
    const entry = { kind: m[4] ? m[4].trim() : 'function', min: p.min, max: p.max, priv, line: lineOf(src, m.index) };
    // private members are kept, flagged, so a private call from inside the same class still resolves
    (m[3] ? info.statics : info.inst)[name] = entry;
  }
  const vRe = /\b((?:public|protected|private|internal)\s+)?(static\s+)?(const|var)\s+(\w+)\s*:/g;
  while ((m = vRe.exec(src))) {
    // only class-level members: depth 2 (package { class { here )
    const before = src.slice(0, m.index);
    const depth = (before.match(/\{/g) || []).length - (before.match(/\}/g) || []).length;
    if (depth !== 2) continue;
    if (m[1] && /private/.test(m[1])) continue;
    (m[2] ? info.statics : info.inst)[m[4]] = { kind: m[3], pub: true, line: lineOf(src, m.index) };
  }
  return info;
}

asFiles.forEach((rel) => {
  const info = parseClass(rel);
  if (classes[info.name]) err(rel, 1, `duplicate class name ${info.name} (also ${classes[info.name].file})`);
  classes[info.name] = info;
});

// ---------------------------------------------------------------- shared analysis for a chunk of AS code
const SQL_KEYWORDS = new Set(('select from where and or not in is null like escape order by group having limit offset asc desc insert into values update set ' +
  'delete join left right inner outer on as count sum min max avg coalesce case when then else end distinct between exists union all cast length lower upper ' +
  'substr round abs date datetime ifnull nullif replace trim integer text real begin commit rollback current_timestamp strftime total group_concat true false ' +
  'using cross natural primary key sqlite_master type name table or ignore conflict default instr typeof').split(' '));

function analyzeSql(rel, line, sqlText, paramKeys, schemaKnown) {
  const text = sqlText.replace(/'(?:[^']|'')*'/g, "''"); // blank string literals
  const tables = [];
  const aliasMap = {};
  const tRe = /\b(?:FROM|JOIN|INTO|UPDATE)\s+(\w+)(?:\s+(?:AS\s+)?(\w+))?/gi;
  let m;
  while ((m = tRe.exec(text))) {
    const t = m[1];
    if (t.toLowerCase() === 'sqlite_master') continue;
    if (SQL_KEYWORDS.has(t.toLowerCase())) continue; // dynamic SQL: the table name came from a variable, so no literal is left
    if (!schema[t]) { err(rel, line, `SQL uses unknown table "${t}"`); continue; }
    if (!tables.includes(t)) tables.push(t);
    aliasMap[t] = t;
    if (m[2] && !SQL_KEYWORDS.has(m[2].toLowerCase())) aliasMap[m[2]] = t;
  }
  if (!schemaKnown) return;
  // qualified alias.column
  const qRe = /\b(\w+)\.(\w+|\*)/g;
  while ((m = qRe.exec(text))) {
    const tbl = aliasMap[m[1]];
    if (tbl && m[2] !== '*' && !schema[tbl].has(m[2])) err(rel, line, `SQL column "${m[1]}.${m[2]}" not in table ${tbl}`);
  }
  // INSERT columns
  const ins = text.match(/\bINSERT\s+(?:OR\s+\w+\s+)?INTO\s+(\w+)\s*\(([^)]*)\)\s*VALUES\s*\(([\s\S]*?)\)\s*$/i);
  if (ins && schema[ins[1]]) {
    const cols = ins[2].split(',').map((s) => s.trim()).filter(Boolean);
    cols.forEach((c) => { if (!schema[ins[1]].has(c)) err(rel, line, `INSERT column "${c}" not in table ${ins[1]}`); });
    const vals = splitTop(ins[3]).length;
    if (vals !== cols.length) err(rel, line, `INSERT into ${ins[1]} lists ${cols.length} columns but ${vals} values`);
    const tbl = schema[ins[1]];
    void tbl;
  }
  // UPDATE ... SET a = x, b = y
  const upd = text.match(/\bUPDATE\s+(\w+)\s+SET\s+([\s\S]*?)(?:\bWHERE\b|$)/i);
  if (upd && schema[upd[1]]) {
    splitTop(upd[2]).forEach((asg) => {
      const c = asg.trim().match(/^(\w+)\s*=/);
      if (c && !schema[upd[1]].has(c[1])) err(rel, line, `UPDATE column "${c[1]}" not in table ${upd[1]}`);
    });
  }
  // single-table statement: every bare identifier must be a column (or an AS alias, or a function/keyword)
  if (tables.length === 1) {
    const cols = schema[tables[0]];
    const asNames = new Set();
    const asRe = /\bAS\s+(\w+)/gi;
    while ((m = asRe.exec(text))) asNames.add(m[1]);
    const cleaned = text.replace(/:\w+/g, ' ').replace(/\b\w+\.\w+/g, ' ').replace(/\b\d+(\.\d+)?\b/g, ' ');
    const idRe = /\b([A-Za-z_]\w*)\b/g;
    while ((m = idRe.exec(cleaned))) {
      const w = m[1];
      const lw = w.toLowerCase();
      if (SQL_KEYWORDS.has(lw) || cols.has(w) || asNames.has(w) || w === tables[0] || aliasMap[w]) continue;
      if (/^[A-Z_]+$/.test(w) && SQL_KEYWORDS.has(lw)) continue;
      warn(rel, line, `SQL identifier "${w}" is not a column of ${tables[0]} (check spelling or a dynamic fragment)`);
    }
  }
  // named parameters
  const used = new Set();
  const pRe = /:(\w+)/g;
  while ((m = pRe.exec(text))) used.add(m[1]);
  if (paramKeys) {
    used.forEach((k) => { if (!paramKeys.includes(k)) err(rel, line, `SQL parameter :${k} has no key in the params object`); });
    paramKeys.forEach((k) => { if (!used.has(k)) err(rel, line, `params key "${k}" is not used by the SQL (AIR rejects unknown parameters)`); });
  }
}

/** Extracts the literal text of an expression made of string literals joined with + (null when no literal is present). */
function literalOf(expr) {
  const parts = [];
  const re = /"((?:[^"\\]|\\.)*)"|'((?:[^'\\]|\\.)*)'/g;
  let m;
  while ((m = re.exec(expr))) parts.push((m[1] !== undefined ? m[1] : m[2]).replace(/\\(.)/g, '$1'));
  return parts.length ? parts.join('') : null;
}

function objectKeys(expr) {
  const t = expr.trim();
  if (!t.startsWith('{') || matchClose(t, 0) !== t.length - 1) return null;
  return splitTop(t.slice(1, -1)).map((p) => { const k = p.match(/^\s*([A-Za-z_]\w*)\s*:/); return k ? k[1] : null; }).filter(Boolean);
}

function analyzeCode(rel, src, selfInfo, lineBase, importsText) {
  // 2. Known.method( and Known.NAME
  const refRe = /\b([A-Z]\w*)\.(\w+)(\s*\()?/g;
  let m;
  // blank string literals so text such as "JobScheduler.tick" inside a message is not treated as a reference
  const codeOnly = src.replace(/"(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*'/g, (s) => s.replace(/[^\n]/g, '_'));
  while ((m = refRe.exec(codeOnly))) {
    const cls = classes[m[1]];
    if (!cls) continue;
    const line = lineBase + lineOf(src, m.index) - 1;
    if (src[m.index - 1] === '.' ) continue; // part of a longer chain such as a.B.c
    const member = cls.statics[m[2]];
    if (!member) {
      if (cls.inst[m[2]]) err(rel, line, `${m[1]}.${m[2]} is an instance member and is used as static`);
      else err(rel, line, `${m[1]}.${m[2]} does not exist`);
      continue;
    }
    if (member.priv && !(selfInfo && selfInfo.name === cls.name)) {
      err(rel, line, `${m[1]}.${m[2]} is private and used from outside ${cls.name}`);
      continue;
    }
    if (m[3]) {
      if (member.kind !== 'function') { err(rel, line, `${m[1]}.${m[2]} is not a function`); continue; }
      const open = m.index + m[0].length - 1;
      const close = matchClose(src, open);
      const args = splitTop(src.slice(open + 1, close));
      if (args.length < member.min || args.length > member.max) {
        err(rel, line, `${m[1]}.${m[2]} called with ${args.length} argument(s); expects ${member.min}${member.max === member.min ? '' : '..' + member.max}`);
      }
    }
    // 4. import needed for use from another package
    if (selfInfo && cls.pkg !== selfInfo.pkg && !new RegExp('\\bimport\\s+' + cls.pkg.replace(/\./g, '\\.') + '\\.(' + cls.name + '|\\*)\\s*;').test(importsText)) {
      err(rel, line, `${m[1]} (package ${cls.pkg}) is used but not imported`);
      cls.__reported = cls.__reported || {};
    }
  }
  // 3. db. and ctx. members
  const dbCls = classes.Database;
  const ctxCls = classes.Context;
  const memberRe = /\b(db|ctx)\.(\w+)(\s*\()?/g;
  // a local variable or parameter named db/ctx with another type (for example a Date called db) is not the Database
  const otherTyped = {};
  const declRe = /\b(?:var|const)?\s*\b(db|ctx)\s*:\s*(\w+)/g;
  while ((m = declRe.exec(src))) { if (!['Database', 'Context'].includes(m[2])) otherTyped[m[1]] = true; }
  while ((m = memberRe.exec(src))) {
    if (src[m.index - 1] === '.') continue;
    if (otherTyped[m[1]]) continue;
    const target = m[1] === 'db' ? dbCls : ctxCls;
    if (!target) continue;
    if (!target.inst[m[2]] && !(m[1] === 'ctx' && ['db', 'session'].includes(m[2]))) {
      if (m[1] === 'ctx' && m[2] === 'db') continue;
      err(rel, lineBase + lineOf(src, m.index) - 1, `${m[1]}.${m[2]} is not a member of ${target.name}`);
    } else if (m[3] && target.inst[m[2]] && target.inst[m[2]].kind === 'function') {
      const open = m.index + m[0].length - 1;
      const close = matchClose(src, open);
      const args = splitTop(src.slice(open + 1, close));
      const e = target.inst[m[2]];
      if (args.length < e.min || args.length > e.max) {
        err(rel, lineBase + lineOf(src, m.index) - 1, `${m[1]}.${m[2]} called with ${args.length} argument(s); expects ${e.min}${e.max === e.min ? '' : '..' + e.max}`);
      }
    }
  }
  // 5. SQL passed to db calls
  const callRe = /\b(?:db|ctx\.db|d)\.(query|one|scalar|insert|exec)\s*\(/g;
  while ((m = callRe.exec(src))) {
    const open = m.index + m[0].length - 1;
    const close = matchClose(src, open);
    if (close < 0) continue;
    const args = splitTop(src.slice(open + 1, close));
    const lit = literalOf(args[0] || '');
    if (lit === null || !/^\s*(SELECT|INSERT|UPDATE|DELETE)\b/i.test(lit)) continue;
    const keys = args[1] !== undefined ? objectKeys(args[1]) : [];
    analyzeSql(rel, lineBase + lineOf(src, m.index) - 1, lit, keys, true);
  }
  // 8. reserved words as variable names and duplicate var per function
  const varRe = /\bvar\s+(\w+)\s*:/g;
  while ((m = varRe.exec(src))) {
    if (RESERVED.has(m[1]) && !NOT_RESERVED_NAMES.has(m[1])) err(rel, lineBase + lineOf(src, m.index) - 1, `variable name "${m[1]}" is reserved in ActionScript 3`);
    if (NOT_RESERVED_NAMES.has(m[1])) warn(rel, lineBase + lineOf(src, m.index) - 1, `variable name "${m[1]}" is risky in ActionScript 3`);
  }
  const fnRe = /\bfunction\s*(?:\w+\s*)?\(/g;
  while ((m = fnRe.exec(src))) {
    const open = m.index + m[0].length - 1;
    const close = matchClose(src, open);
    if (close < 0) continue;
    const bodyOpen = src.indexOf('{', close);
    if (bodyOpen < 0 || /;/.test(src.slice(close, bodyOpen))) continue;
    const bodyClose = matchClose(src, bodyOpen);
    if (bodyClose < 0) continue;
    let body = src.slice(bodyOpen + 1, bodyClose);
    // remove nested function bodies so their locals do not count against this function
    let nested;
    const nRe = /\bfunction\s*(?:\w+\s*)?\(/g;
    while ((nested = nRe.exec(body))) {
      const nOpen = body.indexOf('(', nested.index);
      const nClose = matchClose(body, nOpen);
      const nb = body.indexOf('{', nClose);
      if (nb < 0) break;
      const nbc = matchClose(body, nb);
      if (nbc < 0) break;
      body = body.slice(0, nb + 1) + ' '.repeat(nbc - nb - 1) + body.slice(nbc);
      nRe.lastIndex = nb + 1;
    }
    const seen = new Set(parseParams(src.slice(open + 1, close)).names);
    const vr = /\bvar\s+(\w+)\s*:/g;
    let v;
    while ((v = vr.exec(body))) {
      if (seen.has(v[1])) warn(rel, lineBase + lineOf(src, bodyOpen + 1 + v.index) - 1, `"${v[1]}" is declared twice in one function (AS3 has function scope)`);
      seen.add(v[1]);
    }
  }
}

// ---------------------------------------------------------------- .as files
asFiles.forEach((rel) => {
  const info = classes[path.posix.basename(rel, '.as')];
  if (!info) return;
  if (rel === 'src/pi/db/SchemaSql.as') return;
  const imports = (info.src.match(/^\s*import\s+[\w.*]+\s*;/gm) || []).join('\n');
  // 4. imports resolve
  const impRe = /^\s*import\s+([\w.]+)\s*;/gm;
  let m;
  while ((m = impRe.exec(info.src))) {
    if (m[1].startsWith('pi.')) {
      const cn = m[1].split('.').pop();
      if (!classes[cn] || classes[cn].pkg + '.' + cn !== m[1]) {
        if (!mxmlFiles.some((f) => f.endsWith('/' + cn + '.mxml') && m[1] === f.replace(/^src\//, '').replace(/\.mxml$/, '').replace(/\//g, '.'))) {
          err(rel, lineOf(info.src, m.index), `import ${m[1]} does not resolve to a project class`);
        }
      }
    }
  }
  analyzeCode(rel, info.src, info, 1, imports);
});

// ---------------------------------------------------------------- test suites
(function checkTests() {
  const testFiles = asFiles.filter((f) => f.startsWith('src/pi/test/'));
  const suiteList = testFiles.filter((f) => /\/Suites[A-Z]\d?\.as$/.test(f)).map((f) => read(f)).join('\n');
  const support = new Set(['TestCase', 'TestFailure', 'TestRunner', 'TestSupport', 'TestMain', 'AllSuites', 'ClaimFixture', 'BillingFixture']);
  testFiles.forEach((rel) => {
    const name = path.posix.basename(rel, '.as');
    const info = classes[name];
    if (!info || support.has(name) || /^Suites[A-Z]\d?$/.test(name)) return;
    if (/Fixture$|Support$|Helper$/.test(name)) return;
    if (info.ext !== 'TestCase') err(rel, 1, `test class ${name} does not extend TestCase`);
    if (!info.inst.register) err(rel, 1, `test class ${name} has no register()`);
    if (!new RegExp('\\b' + name + '\\b').test(suiteList)) warn(rel, 1, `test class ${name} is not listed in any Suites*.as file`);
    const names = [];
    const re = /\badd\(\s*"([^"]+)"\s*,\s*function\b/g;
    let m;
    while ((m = re.exec(info.src))) {
      if (names.includes(m[1])) err(rel, lineOf(info.src, m.index), `duplicate test name "${m[1]}" in ${name}`);
      names.push(m[1]);
    }
    if (names.length === 0) warn(rel, 1, `test class ${name} declares no tests`);
  });
  ['SuitesA', 'SuitesA2', 'SuitesB', 'SuitesC', 'SuitesD1', 'SuitesD2', 'AllSuites', 'TestMain'].forEach((s) => {
    if (!classes[s]) warn('src/pi/test', 1, `${s}.as is missing`);
  });
})();

// ---------------------------------------------------------------- mxml
const mxmlSummary = { files: mxmlFiles.length, scriptBlocks: 0 };
mxmlFiles.forEach((rel) => {
  const raw = read(rel);
  const noComments = raw.replace(/<!--[\s\S]*?-->/g, (c) => c.replace(/[^\n]/g, ' '));
  const scripts = [];
  let markup = noComments.replace(/<mx:Script[^>]*>([\s\S]*?)<\/mx:Script>/g, (all, body, idx) => {
    const code = body.replace('<![CDATA[', '         ').replace(']]>', '   ');
    scripts.push({ code, line: lineOf(noComments, idx + all.indexOf(body)) });
    return all.replace(/[^\n]/g, ' ');
  });
  mxmlSummary.scriptBlocks += scripts.length;
  // balanced tags + unique ids
  const stack = [];
  const ids = new Set();
  const tre = /<(\/?)([A-Za-z][\w:.-]*)((?:[^>"']|"[^"]*"|'[^']*')*?)(\/?)>/g;
  let m;
  while ((m = tre.exec(markup))) {
    const [, close, tag, attrs, self] = m;
    const line = lineOf(markup, m.index);
    if (!close) {
      const id = attrs.match(/\bid="([^"]+)"/);
      if (id) { if (ids.has(id[1])) err(rel, line, `duplicate id "${id[1]}"`); ids.add(id[1]); }
      const ui = tag.match(/^ui:(\w+)$/);
      if (ui && !mxmlFiles.includes('src/pi/ui/' + ui[1] + '.mxml') && !asFiles.includes('src/pi/ui/' + ui[1] + '.as')) err(rel, line, `component ui:${ui[1]} has no file in src/pi/ui`);
      if (!self) stack.push(tag);
    } else if (stack.pop() !== tag) { err(rel, line, `unbalanced </${tag}>`); break; }
  }
  if (stack.length) err(rel, 1, `unclosed tags: ${stack.join(', ')}`);
  // handlers
  const fnNames = new Set();
  scripts.forEach((s) => { const re = /\bfunction\s+(?:get\s+|set\s+)?(\w+)\s*\(/g; let f; while ((f = re.exec(s.code))) fnNames.add(f[1]); });
  const hre = /\b(?:click|change|creationComplete|initialize|enter|doubleClick|itemDoubleClick|itemClick|closing|close|show|valueCommit|keyDown|selectedIndex|result|fault|complete|invoke|applicationComplete)="([^"]*)"/g;
  const allow = new Set(['trace', 'String', 'Number', 'int', 'uint', 'Boolean', 'parseInt', 'parseFloat', 'isNaN', 'Array', 'Object', 'Math', 'event', 'callLater', 'dispatchEvent', 'setFocus', 'invalidateDisplayList']);
  while ((m = hre.exec(markup))) {
    const call = /\b([a-z]\w*)\s*\(/g;
    let c;
    while ((c = call.exec(m[1]))) {
      if (!fnNames.has(c[1]) && !allow.has(c[1]) && !/\./.test(m[1].slice(Math.max(0, c.index - 1), c.index))) {
        warn(rel, lineOf(markup, m.index), `handler calls ${c[1]}() which is not defined in this file's script`);
      }
    }
  }
  const info = { pkg: 'pi.ui', name: path.posix.basename(rel, '.mxml') };
  const importsText = scripts.map((s) => (s.code.match(/^\s*import\s+[\w.*]+\s*;/gm) || []).join('\n')).join('\n');
  scripts.forEach((s) => {
    const code = stripComments(s.code);
    const impRe = /^\s*import\s+(pi\.[\w.]+)\s*;/gm;
    let im;
    while ((im = impRe.exec(code))) {
      const cn = im[1].split('.').pop();
      const isMxml = mxmlFiles.some((f) => f.replace(/^src\//, '').replace(/\.mxml$/, '').replace(/\//g, '.') === im[1]);
      if (!isMxml && (!classes[cn] || classes[cn].pkg + '.' + cn !== im[1])) err(rel, s.line + lineOf(code, im.index) - 1, `import ${im[1]} does not resolve to a project class`);
    }
    analyzeCode(rel, code, info, s.line, importsText);
  });
  // bindings/attributes can call project statics too
  const attrRe = /="([^"]*\b[A-Z]\w*\.\w+\([^"]*)"/g;
  while ((m = attrRe.exec(markup))) {
    const sub = m[1];
    const rr = /\b([A-Z]\w*)\.(\w+)\s*\(/g;
    let r;
    while ((r = rr.exec(sub))) {
      if (classes[r[1]] && !classes[r[1]].statics[r[2]]) err(rel, lineOf(markup, m.index), `${r[1]}.${r[2]} does not exist`);
    }
  }
});

// ---------------------------------------------------------------- schema and generated file agreement
(function checkGenerated() {
  const gen = read('src/pi/db/SchemaSql.as');
  const tables = Object.keys(schema);
  tables.forEach((t) => { if (!new RegExp('CREATE TABLE ' + t + '\\b').test(gen)) err('src/pi/db/SchemaSql.as', 1, `table ${t} missing from generated file (re-run tools/gen_schema_as.js)`); });
})();

// Const values vs schema CHECK values: every quoted value in a CHECK ( ... IN (...) ) must appear in Const.as
(function checkEnums() {
  const sql = read('sql/schema.sql');
  const constSrc = read('src/pi/core/Const.as');
  const re = /IN \(([^)]+)\)/g;
  let m;
  const seen = new Set();
  while ((m = re.exec(sql))) {
    m[1].split(',').map((s) => s.trim().replace(/^'|'$/g, '')).filter((v) => v && !/^\d+$/.test(v)).forEach((v) => {
      if (seen.has(v)) return;
      seen.add(v);
      if (!constSrc.includes('"' + v + '"') && !['Pending', 'Approved', 'Declined'].includes(v)) warn('src/pi/core/Const.as', 1, `schema allows "${v}" but Const.as has no matching value`);
    });
  }
})();

// ---------------------------------------------------------------- report
const summary = {
  checkedAt: new Date().toISOString(),
  method: 'tools/static_check.js (heuristic; not a compiler)',
  asFiles: asFiles.length,
  mxmlFiles: mxmlFiles.length,
  mxmlScriptBlocks: mxmlSummary.scriptBlocks,
  classes: Object.keys(classes).length,
  schemaTables: Object.keys(schema).length,
  errors: errors.length,
  warnings: warnings.length
};
errors.forEach((e) => console.log('ERROR   ' + e));
warnings.forEach((w) => console.log('WARNING ' + w));
console.log(`\nstatic check: ${summary.asFiles} .as files, ${summary.mxmlFiles} .mxml files, ${summary.classes} classes, ${summary.schemaTables} tables: ` +
  `${summary.errors} error(s), ${summary.warnings} warning(s)`);
const outIdx = process.argv.indexOf('--out');
if (outIdx > 0) {
  fs.writeFileSync(path.resolve(process.argv[outIdx + 1]), JSON.stringify({ ...summary, errorList: errors, warningList: warnings }, null, 2) + '\n', 'utf8');
}
process.exit(errors.length ? 1 : 0);
