import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { engineArguments, parse } from '../skills/setup-optimizer/scripts/analyze.mjs';
import { lastRun, parseTarget, reportPath, saveRun } from '../skills/setup-optimizer/scripts/history.mjs';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const scripts = path.join(root, 'skills', 'setup-optimizer', 'scripts');

function temporary(body) {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'setup-optimizer-')));
  const saved = process.env.CCREC_HOME;
  process.env.CCREC_HOME = path.join(dir, 'ccrec');
  try {
    return body(dir);
  } finally {
    if (saved === undefined) delete process.env.CCREC_HOME;
    else process.env.CCREC_HOME = saved;
    fs.rmSync(dir, { recursive: true, force: true });
  }
}

const mode = (file) => fs.statSync(file).mode & 0o777;

const analysis = (until, category = 'all') => ({
  scope: { category, since: null, until, sessions: 4 },
  totals: { prompts: 9 },
  candidateKeys: ['stop|/p|npm test', 'allow||x'],
  candidates: [{ id: 'hooks-1', key: 'stop|/p|npm test', category: 'hooks', action: 'new', title: 'Run npm test', roi: { occurrences: 5 } }],
});

test('what is asked for becomes the arguments of ccrec optimize', () => {
  const args = (...given) => engineArguments(parse([...given, '--out', 'x']));
  assert.deepEqual(args(), ['optimize', 'all', '--category', 'all']);
  assert.deepEqual(args('--target', 'session:s1', '--since', 'last', '--category', 'hooks'), [
    'optimize', 'session:s1', '--since', 'last', '--category', 'hooks',
  ]);
  assert.deepEqual(args('--target', 'project:/w/shop', '--days', '7'), ['optimize', '/w/shop', '--days', '7', '--category', 'all']);
  assert.throws(() => args('--target', 'shop'), /--target needs/);
  assert.throws(() => args('--category', 'plugins'), /--category/);
  assert.throws(() => args('--days', 'many'), /--days/);
  assert.throws(() => args('--days', '7', '--since', '2026-01-01'), /not both/);
  assert.throws(() => args('--install', 'yes'), /unknown option/);
  assert.throws(() => parse([]), /--out/);
});

test('the last run is the latest over the same target and category', () => {
  temporary(() => {
    assert.equal(lastRun(parseTarget('all')), null);
    const save = (target, until, category) =>
      saveRun({ target: parseTarget(target), analysis: analysis(until, category), proposals: [], report: `/${until}.md` });
    save('all', '2026-10-02T00:00:00Z');
    save('all', '2026-10-01T00:00:00Z');
    save('all', '2026-10-03T00:00:00Z', 'hooks');
    save('project:/w/shop', '2026-10-04T00:00:00Z');
    assert.equal(lastRun(parseTarget('all')).run.until, '2026-10-02T00:00:00Z');
    assert.equal(lastRun(parseTarget('all'), 'hooks').run.until, '2026-10-03T00:00:00Z');
    assert.equal(lastRun(parseTarget('project:/w/shop/')).run.until, '2026-10-04T00:00:00Z');
    assert.equal(lastRun(parseTarget('project:/w/other')), null);
  });
});

test('a run keeps the proposals by what they are, for its owner only', () => {
  temporary((dir) => {
    const { file, dropped } = saveRun({
      target: parseTarget('all'),
      analysis: analysis('2026-10-02T00:00:00Z'),
      proposals: [{ id: 'hooks-1', title: 'テストを自動で実行' }, { id: 'made-up' }],
      report: '/r.md',
    });
    assert.deepEqual(dropped, ['made-up']);
    const run = JSON.parse(fs.readFileSync(file, 'utf8'));
    assert.deepEqual(run.proposals, [
      { key: 'stop|/p|npm test', title: 'テストを自動で実行', category: 'hooks', action: 'new', occurrences: 5 },
    ]);
    assert.deepEqual(run.candidates, ['stop|/p|npm test', 'allow||x']);
    assert.equal(mode(file), 0o600);
    assert.equal(mode(path.join(dir, 'ccrec', 'setup-optimizer')), 0o700);
    const first = reportPath(new Date(2026, 9, 2));
    assert.match(first, /setup-review-2026-10-02\.md$/);
    fs.writeFileSync(first, '');
    assert.match(reportPath(new Date(2026, 9, 2)), /setup-review-2026-10-02-2\.md$/);
  });
});

/** One session in which the linter was run by hand after an edit, with a key in the prompt. */
function transcript(id, project, key) {
  const at = (second) => new Date(Date.now() - 3_600_000 + second * 1000).toISOString();
  const common = { sessionId: id, cwd: project, version: '2.0.0' };
  const call = (n, name, input) => ({
    ...common, type: 'assistant', uuid: `${id}-a${n}`, timestamp: at(n),
    message: {
      id: `${id}-m${n}`, role: 'assistant', model: 'claude-opus-5-5', usage: { input_tokens: 10, output_tokens: 20 },
      content: [{ type: 'tool_use', id: `${id}-t${n}`, name, input }],
    },
  });
  return [
    {
      ...common, type: 'user', uuid: `${id}-u`, timestamp: at(0), promptSource: 'typed',
      message: { role: 'user', content: `${id}: change the colour, the key is ${key}` },
    },
    call(1, 'Edit', { file_path: path.join(project, 'src/a.ts'), old_string: 'a', new_string: 'b' }),
    call(2, 'Bash', { command: 'npm run lint' }),
  ].map((line) => JSON.stringify(line)).join('\n') + '\n';
}

const built = fs.existsSync(path.join(root, 'lib', 'ccrec-engine.jar'));

test('from the recordings to a report, and to what became of it', { skip: built ? false : 'the engine is not built' }, () => {
  temporary((dir) => {
    const project = path.join(dir, 'shop');
    const transcripts = path.join(dir, 'transcripts');
    const claude = path.join(dir, 'claude');
    for (const folder of [path.join(project, '.git'), transcripts, claude]) fs.mkdirSync(folder, { recursive: true });
    const key = `sk-ant-api03-${'abcdefghij'.repeat(3)}`;
    for (const id of ['one', 'two', 'three', 'four']) fs.writeFileSync(path.join(transcripts, `${id}.jsonl`), transcript(id, project, key));
    const env = { ...process.env, CLAUDE_CONFIG_DIR: claude };
    const run = (script, ...args) => {
      const result = spawnSync(process.execPath, [script, ...args], { encoding: 'utf8', env });
      assert.equal(result.status, 0, result.stderr);
      return result.stdout;
    };
    run(path.join(root, 'bin', 'ccrec.js'), 'import', transcripts);

    const out = path.join(dir, 'analysis.json');
    const target = `project:${project}`;
    const analyze = (...args) => {
      run(path.join(scripts, 'analyze.mjs'), '--target', target, ...args, '--out', out);
      return JSON.parse(fs.readFileSync(out, 'utf8'));
    };
    const first = analyze('--days', '7');
    assert.equal(mode(out), 0o600);
    assert.ok(!fs.readFileSync(out, 'utf8').includes('abcdefghijabcdefghij'), 'a secret got out');
    assert.equal(first.scope.sessions, 4);
    assert.equal(first.comparison, undefined);
    const hook = first.candidates.find((c) => c.kind === 'post-tool-use');
    assert.equal(hook.draft.path, path.join(project, '.claude', 'settings.json'));

    const report = run(path.join(scripts, 'history.mjs'), 'report-path').trim();
    fs.writeFileSync(report, '# Setup review\n');
    const proposals = path.join(dir, 'proposals.json');
    fs.writeFileSync(proposals, JSON.stringify([{ id: hook.id, title: 'Lint after each edit' }]));
    run(path.join(scripts, 'history.mjs'), 'save', '--target', target, '--analysis', out, '--proposals', proposals, '--report', report);
    assert.equal(mode(report), 0o600);

    // Taken up: the hook is there now.
    fs.mkdirSync(path.join(project, '.claude'));
    fs.writeFileSync(hook.draft.path, hook.draft.content);
    const second = analyze('--days', '7');
    assert.deepEqual(second.comparison.proposals.map((p) => [p.title, p.status]), [['Lint after each edit', 'gone']]);
    assert.equal(second.setup.hooks.length, 1);
    assert.deepEqual(second.comparison.newSince, []);
  });
});
