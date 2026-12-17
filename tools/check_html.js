#!/usr/bin/env node
// Checks the two generated HTML pages: balanced tags and relative links that resolve to existing files.
'use strict';
const fs = require('fs');
const path = require('path');
const ROOT = path.resolve(__dirname, '..');
const VOID = new Set(['meta', 'br', 'hr', 'img', 'input', 'link']);
let problems = 0;
['docs/project-summary.html', 'docs/token-usage-and-time.html'].forEach((rel) => {
  const file = path.join(ROOT, rel);
  if (!fs.existsSync(file)) { console.log(`FAIL ${rel}: missing`); problems++; return; }
  const html = fs.readFileSync(file, 'utf8').replace(/<style>[\s\S]*?<\/style>/g, '');
  const stack = [];
  const re = /<(\/?)([a-zA-Z][a-zA-Z0-9]*)\b[^>]*?(\/?)>/g;
  let m;
  while ((m = re.exec(html))) {
    const [, close, tag0, self] = m;
    const tag = tag0.toLowerCase();
    if (VOID.has(tag) || self) continue;
    if (!close) stack.push(tag);
    else if (stack.pop() !== tag) { console.log(`FAIL ${rel}: unbalanced </${tag}> near index ${m.index}`); problems++; break; }
  }
  if (stack.length) { console.log(`FAIL ${rel}: unclosed ${stack.join(',')}`); problems++; }
  const hre = /href="([^"]+)"/g;
  let h;
  let n = 0;
  while ((h = hre.exec(html))) {
    const href = h[1];
    n++;
    if (/^(https?:|#|mailto:)/.test(href)) continue;
    if (!fs.existsSync(path.resolve(path.dirname(file), decodeURI(href.split('#')[0])))) { console.log(`FAIL ${rel}: broken link ${href}`); problems++; }
  }
  console.log(`checked ${rel}: ${n} links`);
});
console.log(problems ? `${problems} problem(s)` : 'html ok: tags balanced, relative links resolve');
process.exit(problems ? 1 : 0);
