
const fs = require('fs');
const path = require('path');
const root = process.argv[2] || '.';
const patterns = [/step_tick$/, /^step_/, /:step$/, /:step_/, /on_state_message$/, /on_fx_message$/, /on_frame$/, /relayout$/, /Relayout$/, /FrameUpdate/];
function walk(dir, out=[]) {
  for (const e of fs.readdirSync(dir, {withFileTypes:true})) {
    const p = path.join(dir, e.name);
    if (e.isDirectory()) { if (e.name !== 'packages') walk(p, out); }
    else if (e.name.endsWith('.lua')) out.push(p);
  }
  return out;
}
function mask(src) {
  // replace comments and strings with spaces, keep newlines
  let out = src.split('');
  let i=0, n=src.length;
  const blank = (a,b) => { for (let k=a;k<b;k++) if (out[k] !== '\n') out[k]=' '; };
  while (i<n) {
    const c = src[i];
    if (c==='-' && src[i+1]==='-') {
      let j=i+2;
      const m = src.slice(i).match(/^--\[(=*)\[/);
      if (m) { const close=']'+m[1]+']'; const e=src.indexOf(close, i+2+m[0].length); j = e<0? n : e+close.length; }
      else { j = src.indexOf('\n', i); if (j<0) j=n; }
      blank(i,j); i=j;
    } else if (c==='"' || c==="'") {
      let j=i+1;
      while (j<n) { if (src[j]==='\\') j+=2; else if (src[j]===c) { j++; break; } else j++; }
      blank(i,j); i=j;
    } else if (c==='[' && /^\[(=*)\[/.test(src.slice(i))) {
      const m = src.slice(i).match(/^\[(=*)\[/); const close=']'+m[1]+']';
      const e=src.indexOf(close, i+m[0].length); let j = e<0? n : e+close.length;
      blank(i,j); i=j;
    } else i++;
  }
  return out.join('');
}
function findFunctions(code) {
  const tokens = [];
  const re = /[A-Za-z_][A-Za-z0-9_]*(?:[.:][A-Za-z_][A-Za-z0-9_]*)*|\S/g;
  let m;
  while ((m = re.exec(code))) tokens.push({t:m[0], i:m.index});
  const fns = [];
  const stack = [];
  let pendingFn = null;
  for (let k=0;k<tokens.length;k++) {
    const t = tokens[k].t;
    if (t === 'function') {
      let name = '(anonymous)';
      const next = tokens[k+1] && tokens[k+1].t;
      if (next && /^[A-Za-z_]/.test(next)) { name = next; k++; }
      pendingFn = {name, start: tokens[k].i};
      continue;
    }
    if (t === 'if' || t === 'for' || t === 'while' || t === 'repeat' || t === 'do') { stack.push(t); continue; }
    if (t === 'until') { // closes repeat
      for (let s=stack.length-1;s>=0;s--) if (stack[s]==='repeat') { stack.splice(s,1); break; }
      continue;
    }
    if (t === 'end') {
      const top = stack.pop();
      if (top === 'function' && pendingFn === null) {
        // find function entry on stack marker
      }
      if (top && top.fn) {
        fns.push({name: top.fn.name, start: top.fn.start, end: tokens[k].i});
      }
      continue;
    }
    if (t === 'function' || pendingFn) {
      // handled above; push function marker when encountering 'function' token
    }
    // push function marker: we handle by checking previous token? simpler below
  }
  return fns;
}
// simpler stack-based function finder
function findFunctions2(code) {
  const tokens = [];
  const re = /[A-Za-z_][A-Za-z0-9_]*(?:[.:][A-Za-z_][A-Za-z0-9_]*)*|\S/g;
  let m; while ((m = re.exec(code))) tokens.push({t:m[0], i:m.index});
  const fns = []; const stack = [];
  for (let k=0;k<tokens.length;k++) {
    const t = tokens[k].t;
    if (t === 'function') {
      let name='(anonymous)', start=tokens[k].i;
      let j=k+1;
      if (tokens[j] && /^[A-Za-z_]/.test(tokens[j].t)) { name=tokens[j].t; j++; }
      stack.push({kind:'function', name, start});
      k = j-1;
      continue;
    }
    if (t === 'if' || t === 'do') { stack.push({kind:t}); continue; }
    if (t === 'repeat') { stack.push({kind:'repeat'}); continue; }
    if (t === 'until') { for (let s=stack.length-1;s>=0;s--) if (stack[s].kind==='repeat') { stack.splice(s,1); break; } continue; }
    if (t === 'end') {
      const top = stack.pop();
      if (top && top.kind === 'function') fns.push({name:top.name, start:top.start, end:tokens[k].i});
    }
  }
  return fns;
}
const hits = [];
for (const rel of ['common','server','client']) {
  for (const file of walk(path.join(root, rel))) {
    const src = fs.readFileSync(file, 'utf8');
    const code = mask(src);
    const fns = findFunctions2(code);
    for (const fn of fns) {
      if (!patterns.some(p => p.test(fn.name))) continue;
      const body = code.slice(fn.start, fn.end);
      const lines = body.split('\n');
      const startLine = code.slice(0, fn.start).split('\n').length;
      let allocs = 0, details = [];
      lines.forEach((ln, idx) => {
        if (/\{[^}]*\}/.test(ln) || /\{\s*$/.test(ln) || /=\s*\{/.test(ln)) { allocs++; details.push((startLine+idx)+': table ' + src.split('\n')[startLine+idx-1].trim().slice(0,90)); }
        if (/\.\./.test(ln) && !/^\s*--/.test(ln)) { allocs++; details.push((startLine+idx)+': concat ' + src.split('\n')[startLine+idx-1].trim().slice(0,90)); }
        if (/string\.format|table\.concat|table\.unpack|\{table\.unpack/.test(ln)) { allocs++; details.push((startLine+idx)+': call ' + src.split('\n')[startLine+idx-1].trim().slice(0,90)); }
      });
      if (allocs > 0) hits.push({file: path.relative(root,file), fn: fn.name, startLine, allocs, details});
    }
  }
}
console.log('HOTPATH candidate functions with allocation-like tokens:', hits.length);
for (const h of hits) {
  console.log(h.file + ' :: ' + h.fn + ' @' + h.startLine + ' allocTokens=' + h.allocs);
  for (const d of h.details.slice(0,8)) console.log('    ' + d);
}
