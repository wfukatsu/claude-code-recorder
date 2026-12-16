#!/usr/bin/env node
// Has ccrec compare the recordings with how Claude Code is set up, read-only, and keeps the answer:
//
//   node analyze.mjs --target all|project:<folder>|session:<id> [--days 30 | --since last|<date>]
//                    [--until <date>] [--category all|skills|instructions|hooks|agents|permissions]
//                    [--limit 30] --out <file>
//
// The counting is `ccrec optimize`, which changes nothing, neither in the database nor in the setup.
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { CATEGORIES, parseTarget } from './history.mjs';

const VALUES = ['--target', '--days', '--since', '--until', '--category', '--limit', '--out'];

export function parse(argv) {
  const options = { target: 'all', category: 'all' };
  for (let i = 0; i < argv.length; i += 2) {
    if (!VALUES.includes(argv[i])) throw new Error(`unknown option ${argv[i]}`);
    if (argv[i + 1] === undefined) throw new Error(`${argv[i]} needs a value`);
    options[argv[i].slice(2)] = argv[i + 1];
  }
  if (options.days !== undefined && !(Number(options.days) > 0)) throw new Error('--days needs a positive number');
  if (options.days !== undefined && options.since !== undefined && options.since !== 'last') throw new Error('give --days or --since, not both');
  if (!CATEGORIES.includes(options.category)) throw new Error(`--category is one of ${CATEGORIES.join(', ')}`);
  if (!options.out) throw new Error('--out is required');
  return options;
}

/** The arguments of `ccrec optimize` for what was asked. */
export function engineArguments(options) {
  const target = parseTarget(options.target);
  const what = target.kind === 'all' ? 'all' : target.kind === 'session' ? `session:${target.sessionId}` : target.project;
  const args = ['optimize', what];
  for (const name of ['days', 'since', 'until', 'category', 'limit']) {
    if (options[name] !== undefined) args.push(`--${name}`, String(options[name]));
  }
  return args;
}

/** The major version of a java executable, or null when it does not run. */
function javaMajor(java) {
  const result = spawnSync(java, ['-version'], { encoding: 'utf8' });
  if (result.error || result.status !== 0) return null;
  const match = /version "(?:1\.)?(\d+)/.exec(`${result.stderr}${result.stdout}`);
  return match ? Number(match[1]) : null;
}

/** Java 17 or later, looked for where ccrec's own scripts look. */
function findJava() {
  const candidates = [];
  if (process.env.CCREC_JAVA) candidates.push(process.env.CCREC_JAVA);
  if (process.env.JAVA_HOME) candidates.push(path.join(process.env.JAVA_HOME, 'bin', 'java'));
  candidates.push('java');
  candidates.push(path.join(os.homedir(), '.sdkman', 'candidates', 'java', 'current', 'bin', 'java'));
  if (fs.existsSync('/usr/libexec/java_home')) {
    const home = spawnSync('/usr/libexec/java_home', ['-v', '17+'], { encoding: 'utf8' });
    if (home.status === 0 && home.stdout.trim()) candidates.push(path.join(home.stdout.trim(), 'bin', 'java'));
  }
  candidates.push('/opt/homebrew/opt/openjdk/bin/java', '/usr/local/opt/openjdk/bin/java');
  return candidates.find((java) => (javaMajor(java) ?? 0) >= 17) ?? null;
}

/**
 * ccrec from the package this skill came with, or else the one on PATH. Installed as a Claude Code
 * plugin, the skill sits in a copy of the repository, which has the launcher but not the built
 * engine: that copy is passed over for the ccrec that records.
 */
function ccrecCommand() {
  const here = path.dirname(fs.realpathSync(fileURLToPath(import.meta.url)));
  const root = path.resolve(here, '..', '..', '..');
  const bundled = path.join(root, 'bin', 'ccrec.js');
  const built = fs.existsSync(path.join(root, 'lib', 'ccrec-engine.jar'));
  return fs.existsSync(bundled) && built ? [process.execPath, [bundled]] : ['ccrec', []];
}

function main() {
  const options = parse(process.argv.slice(2));
  const args = engineArguments(options);
  const [command, prefix] = ccrecCommand();
  const version = spawnSync(command, [...prefix, 'version'], { encoding: 'utf8' });
  if (version.error || version.status !== 0) {
    throw new Error('ccrec is not installed or does not run; see https://github.com/wfukatsu/claude-code-recorder#installing');
  }
  const java = findJava();
  if (!java) throw new Error('no Java 17 or later found; set CCREC_JAVA or JAVA_HOME');
  const result = spawnSync(command, [...prefix, ...args], {
    encoding: 'utf8',
    maxBuffer: 256 * 1024 * 1024,
    env: { ...process.env, CCREC_JAVA: java },
  });
  if (result.error) throw result.error;
  if (result.status !== 0) {
    const said = result.stderr.trim().split('\n')[0];
    throw new Error(/unknown command/.test(said) ? `this ccrec (${version.stdout.trim()}) has no "optimize" yet; update it` : said);
  }
  const analysis = JSON.parse(result.stdout);
  // It quotes prompts, so it is for its owner only, wherever it is put.
  fs.writeFileSync(options.out, JSON.stringify(analysis, null, 1), { mode: 0o600 });
  fs.chmodSync(options.out, 0o600);
  console.log(
    `${analysis.scope.sessions} session(s), ${analysis.candidatesFound} candidate(s), ${analysis.candidates.length} of them in ${options.out}`,
  );
}

if (process.argv[1] && fs.realpathSync(process.argv[1]) === fs.realpathSync(fileURLToPath(import.meta.url))) {
  try {
    main();
  } catch (error) {
    console.error(`analyze: ${error.message}`);
    process.exit(1);
  }
}
