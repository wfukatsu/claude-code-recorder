#!/usr/bin/env node
// What each run proposed, kept so that the next one can say what became of it:
//
//   node history.mjs last --target all|project:<folder>|session:<id> [--category <c>]
//   node history.mjs report-path
//   node history.mjs save --target <t> --analysis <a.json> --proposals <p.json> --report <md>
//
// Everything is under $CCREC_HOME/setup-optimizer (~/.ccrec/setup-optimizer), readable by its owner
// only, as the recordings are: a report quotes prompts. `ccrec optimize` reads the runs to compare.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

export const CATEGORIES = ['all', 'skills', 'instructions', 'hooks', 'agents', 'permissions'];

export function home() {
  return path.join(process.env.CCREC_HOME || path.join(os.homedir(), '.ccrec'), 'setup-optimizer');
}

function ensure(dir) {
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  return dir;
}

export function parseTarget(target) {
  if (target === 'all') return { kind: 'all' };
  const session = /^session:(.+)$/.exec(target ?? '');
  if (session) return { kind: 'session', sessionId: session[1] };
  const project = /^project:(.+)$/.exec(target ?? '');
  if (project) return { kind: 'project', project: path.resolve(project[1]) };
  throw new Error(`--target needs all, project:<folder> or session:<id>, not "${target}"`);
}

const sameTarget = (a, b) => a.kind === b.kind && a.sessionId === b.sessionId && a.project === b.project;

/** The latest run over the same target and category, or null. */
export function lastRun(target, category = 'all') {
  const dir = path.join(home(), 'runs');
  if (!fs.existsSync(dir)) return null;
  let latest = null;
  for (const name of fs.readdirSync(dir).filter((n) => n.endsWith('.json'))) {
    const file = path.join(dir, name);
    let run;
    try {
      run = JSON.parse(fs.readFileSync(file, 'utf8'));
    } catch {
      continue;
    }
    const same = run.target && sameTarget(run.target, target) && (run.category ?? 'all') === category;
    if (same && (!latest || run.until > latest.run.until)) latest = { file, run };
  }
  return latest;
}

/** Where today's report goes: a second one the same day gets -2, and so on. */
export function reportPath(now = new Date()) {
  const dir = ensure(path.join(ensure(home()), 'reports'));
  const day = `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}-${String(now.getDate()).padStart(2, '0')}`;
  for (let n = 1; ; n++) {
    const file = path.join(dir, `setup-review-${day}${n === 1 ? '' : `-${n}`}.md`);
    if (!fs.existsSync(file)) return file;
  }
}

/**
 * Keeps a run: what it looked at, and what the report proposed. A proposal is one of the analysis's
 * candidates, by its id; any other cannot be compared next time and is left out, with a word.
 */
export function saveRun({ target, analysis, proposals, report }) {
  const candidates = new Map(analysis.candidates.map((c) => [c.id, c]));
  const dropped = proposals.filter((p) => !candidates.has(p.id)).map((p) => p.id);
  const run = {
    version: 1,
    target,
    category: analysis.scope.category ?? 'all',
    since: analysis.scope.since,
    until: analysis.scope.until,
    createdAt: new Date().toISOString(),
    sessions: analysis.scope.sessions,
    totals: analysis.totals,
    candidates: analysis.candidateKeys,
    proposals: proposals
      .filter((p) => candidates.has(p.id))
      .map((p) => {
        const c = candidates.get(p.id);
        return { key: c.key, title: p.title ?? c.title, category: c.category, action: c.action, occurrences: c.roi.occurrences };
      }),
    report,
  };
  const dir = ensure(path.join(ensure(home()), 'runs'));
  const stamp = run.createdAt.replace(/[-:]/g, '').replace(/\..*/, '').replace('T', '-');
  // Two runs in the same second each keep a file of their own.
  let file = path.join(dir, `${stamp}.json`);
  for (let n = 2; fs.existsSync(file); n++) file = path.join(dir, `${stamp}-${n}.json`);
  fs.writeFileSync(file, `${JSON.stringify(run, null, 1)}\n`, { mode: 0o600 });
  return { file, dropped };
}

function option(args, name, otherwise) {
  const index = args.indexOf(name);
  if (index >= 0 && args[index + 1]) return args[index + 1];
  if (otherwise !== undefined) return otherwise;
  throw new Error(`${name} is required`);
}

function main(argv) {
  const [command, ...args] = argv;
  switch (command) {
    case 'last': {
      const found = lastRun(parseTarget(option(args, '--target')), option(args, '--category', 'all'));
      const run = found?.run;
      console.log(JSON.stringify(found ? { found: true, until: run.until, report: run.report, proposals: run.proposals.length } : { found: false }));
      return;
    }
    case 'report-path':
      console.log(reportPath());
      return;
    case 'save': {
      const read = (name) => JSON.parse(fs.readFileSync(option(args, name), 'utf8'));
      const report = path.resolve(option(args, '--report'));
      if (!fs.existsSync(report)) throw new Error(`no report at ${report}`);
      fs.chmodSync(report, 0o600);
      const { file, dropped } = saveRun({
        target: parseTarget(option(args, '--target')),
        analysis: read('--analysis'),
        proposals: read('--proposals'),
        report,
      });
      console.log(`run kept in ${file}${dropped.length ? `; proposals not kept, ids unknown: ${dropped.join(', ')}` : ''}`);
      return;
    }
    default:
      throw new Error('usage: history.mjs last --target <t> | report-path | save --target <t> --analysis <f> --proposals <f> --report <f>');
  }
}

if (process.argv[1] && fs.realpathSync(process.argv[1]) === fs.realpathSync(fileURLToPath(import.meta.url))) {
  try {
    main(process.argv.slice(2));
  } catch (error) {
    console.error(`history: ${error.message}`);
    process.exit(1);
  }
}
