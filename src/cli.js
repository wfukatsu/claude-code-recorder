import fs from 'node:fs';
import path from 'node:path';
import { jarPath, javaCommand, javaMajorVersion, runEngine, runUi } from './engine.js';
import { runHook } from './hook.js';
import { resolveIdentity } from './identity.js';
import { hooksInstalled, installHooks, uninstallHooks, userSettingsPath } from './install.js';
import { ensureHome, homeDir } from './paths.js';
import { isPaused, pause, resume } from './pause.js';
import { databaseProblem } from './properties.js';
import { queueStatus } from './queue.js';

// An ingest takes seconds, and waits up to a minute for another one: past this, it is not coming.
const STUCK_AFTER_MILLIS = 10 * 60 * 1000;

const HELP = `ccrec — record Claude Code exchanges per account, through ScalarDB

Setup
  ccrec init                     create ~/.ccrec with a SQLite configuration
  ccrec install-hooks            add the recording hooks to ~/.claude/settings.json
      --project                  … to ./.claude/settings.json instead
      --settings <file>          … to a specific settings file
  ccrec uninstall-hooks          remove them (same options)
  ccrec doctor                   check Java, the engine, the configuration, the hooks and
                                 that what the hooks queued is being recorded

Recording
  ccrec import <file|dir>...     record existing transcripts (*.jsonl) under your account
  ccrec ingest                   record everything the hooks queued; run it when "ccrec doctor"
                                 reports sessions waiting (the hooks do this themselves)

Reading
  ccrec whoami                   the account recordings are filed under
  ccrec sessions [--limit n] [--account <id>] [--day yyyymmdd [--org <id>]] [--json]
  ccrec show <session-id> [--full] [--kind k1,k2] [--json]
  ccrec summary <session-id> [--json]
                                 one session at a glance: cost, durations, turns, stops, errors,
                                 tools, permission modes, pull requests, usage
  ccrec usage [<session-id>...] [--json]
                                 tokens and API messages per model: of those sessions, or of
                                 the sessions "ccrec sessions" lists with the same options
  ccrec optimize [all | session:<id> | <project dir>] [--days n | --since <date>] [--until <date>]
               [--category skills|instructions|hooks|agents|permissions] [--limit n]
                                 what your sessions say about your Claude Code setup: Skills,
                                 CLAUDE.md, hooks, subagents, permissions worth having, as JSON
                                 with drafts; it changes nothing
  ccrec export <session-id>... [--out <dir|file.md|->] [--lang en|ja] [--no-tools]
               [--no-thinking] [--max-output n]
                                 the conversation as Markdown, one file per session in --out
                                 (default: here); tool input and output up to n characters
                                 each (default 20000, 0 for all)

Browsing
  ccrec ui [--port n] [--no-open]
                                 browse the recordings in a browser, on this machine only: every
                                 account in the database, in Japanese or English (default port 4127)

Deleting
  ccrec delete <session-id>...   delete recorded sessions for good, with the contents no other
                                 session uses; the hooks stop recording them ("import" still can)
  ccrec delete --before <yyyy-mm-dd> | --older-than <n>d  [--dry-run] [--account <id>]
                                 … your sessions with no activity since then; --dry-run lists them

Other
  ccrec pause | resume           stop recording every session, and go on: what is said in between is
                                 never recorded (the same switch as in the macOS app)
  ccrec version                  the installed version
  ccrec help                     this text

Environment
  CCREC_HOME        data directory (default ~/.ccrec)
  CCREC_ACCOUNT_ID  account id set by an administrator; overrides the Claude login
                    (with CCREC_ACCOUNT_EMAIL, CCREC_ACCOUNT_NAME, CCREC_ORG_ID, CCREC_ORG_NAME)
  CCREC_DISABLE=1   record nothing
  CCREC_JAVA        the java executable to use (default: JAVA_HOME, then PATH)
`;

function packageVersion() {
  return JSON.parse(fs.readFileSync(new URL('../package.json', import.meta.url), 'utf8')).version;
}

function settingsTarget(args) {
  const explicit = args.indexOf('--settings');
  if (explicit >= 0) {
    if (!args[explicit + 1]) throw new Error('--settings needs a file');
    return path.resolve(args[explicit + 1]);
  }
  return args.includes('--project') ? path.resolve('.claude', 'settings.json') : userSettingsPath();
}

function tail(file, lines) {
  try {
    const text = fs.readFileSync(file, 'utf8').trimEnd();
    return text && text.split('\n').slice(-lines).map((line) => `  ${line}`).join('\n');
  } catch {
    return '';
  }
}

function databaseConfiguration(home) {
  const file = path.join(home, 'database.properties');
  try {
    // Java reads the bytes as Latin-1.
    return { file, problem: databaseProblem(fs.readFileSync(file, 'latin1')) };
  } catch (error) {
    return { file, problem: error.code === 'ENOENT' ? 'not there' : error.message };
  }
}

function doctor() {
  const home = homeDir();
  const database = databaseConfiguration(home);
  const java = javaMajorVersion();
  const queue = queueStatus(home);
  const stuck = queue.waiting > 0 && Date.now() - queue.oldest > STUCK_AFTER_MILLIS;
  const ingestLog = path.join(home, 'logs', 'ingest.log');
  const checks = [
    ['Java 17 or later', java !== null && java >= 17, java === null ? `${javaCommand()} not runnable` : `found ${java}`],
    ['engine JAR', fs.existsSync(jarPath()), jarPath()],
    ['ScalarDB configuration', !database.problem, database.problem ? `${database.file}: ${database.problem}` : database.file],
    ['hooks installed', hooksInstalled(userSettingsPath()), userSettingsPath()],
    [
      'queued sessions recorded',
      !stuck,
      queue.waiting === 0
        ? 'none waiting'
        : `${queue.waiting} waiting since ${new Date(queue.oldest).toLocaleString()}`,
    ],
    ['queue entries readable', queue.unreadable === 0, `${queue.unreadable} unreadable in ${path.join(home, 'spool')}`],
  ];
  for (const [name, ok, detail] of checks) {
    console.log(`${ok ? 'ok  ' : 'FAIL'}  ${name}  (${detail})`);
  }
  if (stuck) {
    console.log(`\nRun "ccrec ingest" to record them now. Last lines of ${ingestLog}:`);
    console.log(tail(ingestLog, 8) || '  (empty)');
  }
  if (isPaused()) console.log('note  recording is paused; "ccrec resume" goes on with it');
  const identity = resolveIdentity();
  console.log(`account  ${identity.account.account_id}  via ${identity.account.auth_method}`);
  return checks.every(([, ok]) => ok) ? 0 : 1;
}

export async function main(args) {
  const [command, ...rest] = args;
  switch (command) {
    case undefined:
    case 'help':
    case '--help':
    case '-h':
      console.log(HELP);
      return 0;
    case 'version':
    case '--version':
    case '-v':
      console.log(packageVersion());
      return 0;
    case 'hook':
      return runHook();
    case 'init':
      console.log(ensureHome());
      return 0;
    case 'install-hooks': {
      ensureHome();
      const file = settingsTarget(rest);
      installHooks(file);
      console.log(`hooks added to ${file}`);
      return 0;
    }
    case 'uninstall-hooks': {
      const file = settingsTarget(rest);
      uninstallHooks(file);
      console.log(`hooks removed from ${file}`);
      return 0;
    }
    case 'pause':
      ensureHome();
      pause();
      console.log('recording paused');
      return 0;
    case 'resume':
      resume();
      console.log('recording resumed');
      return 0;
    case 'whoami':
      console.log(JSON.stringify(resolveIdentity(), null, 2));
      return 0;
    case 'doctor':
      return doctor();
    case 'ui':
      // What only this side knows, for the status page.
      return runUi(ensureHome(), rest, resolveIdentity(), {
        version: packageVersion(),
        hooksInstalled: hooksInstalled(userSettingsPath()),
        settingsPath: userSettingsPath(),
      });
    case 'ingest':
    case 'import':
    case 'sessions':
    case 'show':
    case 'delete':
    case 'usage':
    case 'summary':
    case 'export':
    case 'optimize':
      return runEngine(ensureHome(), [command, ...rest], resolveIdentity());
    default:
      console.error(`ccrec: unknown command "${command}"\n`);
      console.error(HELP);
      return 2;
  }
}
