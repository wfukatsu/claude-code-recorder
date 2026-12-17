# Manual

English | [日本語](manual.ja.md)

How to install `ccrec`, use it day to day, look at the recordings in a browser, delete them, and what to do when something goes wrong. What exactly is recorded, and how, is in the [reference](reference.md).

The screens and the command output shown here are from data made up for the purpose.

## Contents

1. [Getting ready](#1-getting-ready)
2. [Recording](#2-recording)
3. [Looking in a browser](#3-looking-in-a-browser)
4. [Looking from the command line](#4-looking-from-the-command-line)
5. [Deleting recordings](#5-deleting-recordings)
6. [Choosing what is not recorded](#6-choosing-what-is-not-recorded)
7. [Changing where it records](#7-changing-where-it-records)
8. [Updating and removing](#8-updating-and-removing)
9. [When something goes wrong](#9-when-something-goes-wrong)
10. [Commands and files](#10-commands-and-files)

## 1. Getting ready

### What you need

| What | Version | How to check |
|---|---|---|
| Node.js | 18 or later | `node --version` |
| Java (a runtime) | 17 or later | `java -version` |
| Claude Code | a version with hooks | `claude --version` |

Java only has to run. The package carries the built engine, so neither a JDK nor a build tool is needed.

### Installing

Get the package (`.tgz`) from the GitHub release and install it with `npm install`.

```bash
gh release download --repo wfukatsu/claude-code-recorder --pattern '*.tgz'
npm install -g ./claude-code-recorder-1.7.0.tgz
ccrec version
```

When `ccrec version` prints a version, it is installed.

It can also be installed straight from the repository. The engine is then built during the install, which needs JDK 17 or later and a network connection to fetch its dependencies.

```bash
npm install -g github:wfukatsu/claude-code-recorder
```

### First setup

```bash
ccrec init            # create ~/.ccrec, set up to record into SQLite
ccrec install-hooks   # add the recording hooks to Claude Code
ccrec doctor          # check that everything is in place
```

`ccrec install-hooks` adds four hooks to `~/.claude/settings.json` and touches nothing else in it. The file as it was is kept, the first time only, as `~/.claude/settings.json.ccrec-bak`.

To record in one project only, run `ccrec install-hooks --project` in that project's directory. The hooks then go into `./.claude/settings.json`.

### Checking that it works

When every line of `ccrec doctor` says `ok`, you are ready.

```
ok    Java 17 or later  (found 17)
ok    engine JAR  (…/claude-code-recorder/lib/ccrec-engine.jar)
ok    ScalarDB configuration  (/Users/alice/.ccrec/database.properties)
ok    hooks installed  (/Users/alice/.claude/settings.json)
ok    queued sessions recorded  (none waiting)
ok    queue entries readable  (0 unreadable in /Users/alice/.ccrec/spool)
account  emp-alice  via env
```

The last line says which account recordings are filed under. For a line that says `FAIL`, see [When something goes wrong](#9-when-something-goes-wrong).

### The macOS app

The app is optional. It shows the same recordings (`~/.ccrec`) in a window and in the menu bar, and needs macOS 14 or later.

1. Download the `.dmg` from the [latest release](https://github.com/wfukatsu/claude-code-recorder/releases/latest): `arm64` for a Mac with Apple silicon, `x86_64` for an Intel Mac.
2. Open it and put `CCRec.app` into the Applications folder.
3. Open the app. macOS stops it the first time, as described below.

#### Opening it the first time

The app is not notarized by Apple, so macOS says that it cannot check it for malicious software. Go on only when you downloaded it from the release page of this repository.

1. Close the warning with "Done". Do not choose "Move to Trash".
2. Open System Settings > Privacy & Security and scroll down to Security.
3. Click "Open Anyway" next to the message about CCRec. The button is there for about an hour after you tried to open the app.
4. Confirm, and enter your login password when asked.

From then on it opens as any other app. A new version may ask again. Apple describes the steps in [Open a Mac app from an unknown developer](https://support.apple.com/guide/mac-help/open-a-mac-app-from-an-unknown-developer-mh40616/mac).

The `ccrec` command installed with npm is not affected.

## 2. Recording

### Recording as you go

Once the hooks are installed, recording needs nothing from you. Each time Claude Code finishes a response, what is new since the last time goes into the database.

- All a hook does is leave a request in a queue. Another process writes to the database, so Claude Code is not kept waiting.
- When a recording did not happen — the laptop was closed, Java could not be found — it is made up for the next time Claude Code responds.
- A Claude Code session already running picks the hooks up from its next response.

### Bringing in what happened before

What happened before the hooks were installed can be recorded from the transcripts Claude Code keeps.

```bash
ccrec import ~/.claude/projects/<project directory>/
ccrec import ~/.claude/projects/<project directory>/<session id>.jsonl
```

- Given a directory, it records every `*.jsonl` in it.
- Running it again records nothing twice: lines already recorded are skipped.
- What it records is filed under the account of whoever runs it. A session that already has records stays with the account that first recorded it.

### Which account it is filed under

```bash
ccrec whoami
```

The account is decided in this order:

1. the environment variable `CCREC_ACCOUNT_ID` (an employee id handed out by an administrator, say)
2. the account Claude Code is logged in with
3. the operating system's user name (`local-<user>`)

## 3. Looking in a browser

### Starting and stopping

```bash
ccrec ui
```

A server starts and a browser opens. If none opens, open the address printed on the terminal.

```
ccrec ui: http://127.0.0.1:4127/?token=…
Ctrl-C stops it.
```

- To stop it, press Ctrl-C in the terminal it was started from.
- The `token=…` in the address is a password that changes at every start. Do not hand the address to anyone.
- It listens on this machine (`127.0.0.1`) only. Nothing else on the network can see it.
- `ccrec ui --port 4200` uses another port. `--no-open` prints the address without opening a browser.

### What every screen has

Across the top:

- **Sessions / Usage / Status** switch between the screens.
- **Account** switches between the accounts that have recordings in the database. It starts on the account of whoever started it.
- **日本語 / English** switches the language.

The browser remembers the language, the account, the period and the order you chose.

### Sessions

![Sessions](images/en/ui-sessions.jpg)

The screen it opens on. The session that was active most recently is at the top.

- **Filters**: the period (the last 7, 30 or 90 days, or all time), the project, and part of the title.
- **Totals**: the number of sessions shown, their API messages, output and input tokens, and cost.
- **Columns**: when it was last active, its title and project (and branch), the models it used, API messages, output tokens, cost.
- **Opening one**: click a title to go to that session.

The cost is what Claude Code itself wrote down for the session. A session it wrote none for shows "–".

### A session

![A session](images/en/ui-session.jpg)

From the top: the title, the project and the times, the main figures (prompts, turns and their duration, output tokens, tool calls and errors, pull requests, cost), and five tabs.

#### The Conversation tab

One row per record.

- **Order**: newest first to begin with, so that the latest of a long session is right there. To read it as a conversation from the top, set "Order" to "Oldest first".
- **What is shown**: checkboxes bring prompts, responses, tools, thinking, context and system records in and out. The numbers in parentheses are counts. Prompts, responses and tools are shown to begin with.
- **Agent**: in a session that used sub-agents, narrow it to one of them. Without that, a sub-agent's records appear among the main thread's at the time it ran.
- **Load more**: up to 500 records are shown at a time; the button at the bottom loads the next ones.

Prompts and responses are open from the start.

- Markdown — headings, lists, tables, code — is laid out.
- A long text is held to about a screenful. "Show all" opens it.
- "As recorded" switches to the characters as they were stored.

The colour at the left of a row and its label say what it is.

| Label | What it is | How it looks |
|---|---|---|
| Prompt | A prompt somebody typed | An orange line at the left |
| Response | Claude's response | A green line at the left |
| Command | A slash command being run | A blue line at the left |
| Notice | A notification, of a background task for instance | A grey background |
| Command output | What a command printed | A grey background |
| Summary after compaction | The summary Claude Code writes when it compacts a conversation | A grey background; closed to begin with |

A tool's row opens when clicked.

![Tools](images/en/ui-tools.jpg)

- Closed, it shows the tool, the gist of the call (Bash's description, a file tool's path) and the size of what came back.
- `Bash` shows its description and command, and the result below.
- `Edit` and `Write` show the file's path, what was removed (red) and what was added (green).
- A call that failed has a red line at the left, and its result says "failed".

In the conversation, a tool call that reached beyond this machine and Claude carries a tag at the right of its row: "↗" and where it went.

#### The Network tab

![Network](images/en/ui-network.jpg)

The tool calls that reached beyond this machine and Claude, gathered in one place: what was sent where, and what came back.

- **The table of destinations**: for each, the way out, the number of calls, how much was sent and received, how many failed, and when it was last called.
- **Filtering by way out**: the checkboxes at the top bring Web, Shell and MCP in and out.
- **Filtering by destination**: click a destination in the table to keep only the calls to it. Click it again to go back.
- **The calls**: listed below. Open a row to see what was sent (the input) and what came back (the result).

There are three ways out.

| Way out | What it covers | How the destination is shown |
|---|---|---|
| Web | `WebFetch`, `WebSearch` and other tools that take an address | The address's host name; a search is `(web search)` |
| Shell | Programs run from `Bash` that talk to the network (`curl`, `wget`, `git push`, `gh`, `npm install`, `ssh` and so on) | The host name in the command; without one, the kind of place, such as `(git remote)` or `(npm registry)` |
| MCP | An MCP server's tools | The host name of an address in the input; without one, `(MCP: server name)` |

These are not counted:

- `localhost`, `127.0.0.1`, private addresses (`10.x`, `192.168.x` and the like), host names without a dot
- Claude itself (`anthropic.com`, `claude.ai`, `claude.com`)
- MCP servers that run on this machine (browser automation, for instance) — unless the input has an outside address

**This is not a capture of the traffic.** It is worked out from the tool's name, the addresses and the contents of the command. So:

- What a script does on its own (`python3 script.py` or `node app.js` opening a connection inside) is not seen.
- A program that talks to the network is counted even when, that time, it did not.
- An address in a file written by a here-document, or in a commit message, is not counted.
- Whether an MCP server stays on this machine cannot be told from its name. The common ones are treated as local from the start. For any other that is local, write its name under `localMcpServers` in `~/.ccrec/config.json` to leave it out.

```json
{ "recordThinking": true, "redact": true, "localMcpServers": ["my-local-server"] }
```

#### The Usage tab

API messages and tokens per model: input, output, thinking, cache read and cache write, and web searches and fetches. Thinking is part of output.

#### The Tools tab

Calls and errors per tool. MCP tools appear as `mcp__<server>__<tool>`.

#### The Details tab

What is known about the session: the entrypoint, Claude Code's version, time spent in the API and in tools, lines changed, where the prompts came from, stop reasons, permission modes, the skills and MCP servers used, pull requests opened, and so on.

### Usage

![Usage](images/en/ui-usage.jpg)

An account's usage over a period.

- **Period and metric**: the selectors at the top choose the period (the last 7, 30 or 90 days) and what is measured (output tokens, input tokens, API messages).
- **The chart**: one bar a day, stacked by model in different colours. Hover over a segment for its day, model and value.
- **By model, by project**: totals over the same period, as tables. The projects also show cost.

A session's usage is counted on the day the session started. A session that ran past midnight is counted whole on its first day.

### Status

Whether recording is working. It is `ccrec doctor` in a browser.

- **Checks**: whether the hooks are installed, whether any session is waiting to be recorded, whether any queue entry is unreadable — each `ok` or `FAIL`.
- **Environment**: the version, where the data is, where it records, the settings. The database password is not shown.
- **Sessions the hooks hold**: for each open session, the last event, when an ingest was asked for, when it was last ingested, and its state.
- **Ingest log**: the last 60 lines of when ingests were started and what they did.

"Refresh" reads it again.

### Exporting as Markdown

"Export as Markdown" at the top right of a session's page saves its conversation as a Markdown file: the prompts and the answers in order, then each sub-agent's under a heading of its own. Choose whether to include the tool calls with their results, and the thinking; both are folded under the answer they belong to. The file is named after the day and the title, such as `2026-10-08_Fix-paging-in-the-order-list_a1a1a1a1.md`. [`ccrec export`](#exporting-as-markdown-1) writes the same file.

### Deleting from the browser

![Confirming a deletion](images/en/ui-delete.jpg)

- **One session**: "Delete session" at the top right of the session's page.
- **Several**: tick the checkboxes at the left of the rows in the list, then "Delete the n selected" in the bar that appears. Up to 50 at a time.

Either way a confirmation appears. "Delete" deletes. **It cannot be undone.** What goes is the same as in [Deleting recordings](#5-deleting-recordings).

When a filter hides a row, its tick is dropped. A session you cannot see is never deleted.

### Finding extensions you do not use (macOS app)

This one is in the macOS app, not in the browser. "Extensions" (`⌘7`) lists the skills, commands, rules, `CLAUDE.md` files and subagents Claude Code has on this Mac, and what the recordings show of their use.

1. Open "Extensions". "To Review" is shown first: what is enabled, with no use recorded in the period. "Used" and "All" show the rest of the list.
2. The rows are grouped by plugin, your own setup, and projects. Click the triangle to open a group. Plugins of which nothing at all was used come first, and are marked.
3. Change the period, search, or filter to narrow the list. While you search, the groups with a match are open.
4. Select a row to read its text, where it is, and why it is or is not in use. A session under "Sessions that used it" opens on a click.

Looking at the list changes nothing. How to change something is in the next section.

"No use recorded" is not "never used". Use from before ccrec was installed, in a deleted session, or left out of the recording is not known. What each state means is in the [reference](reference.md#extensions-of-claude-code).

### Making, managing and sharing extensions (macOS app)

The same "Extensions" screen can change them. Before anything is done you see what it is done to, the scope, and the command that runs or the setting that is rewritten. Nothing changes until you agree. Running sessions see the change after `/reload-plugins` or a restart.

**Making one from past exchanges**

1. Click "Make…". On the left is what the recordings of the last 90 days speak for, such as work you ask for again and again and instructions you repeat.
2. Click "Ask for This" on one of them, or write what you want in your own words on the right. Choose the kind (skill, command, subagent, rule) and where to save it, if you like.
3. Click "Write the Draft". A model writes it from your earlier prompts about the same thing, what was done then, and what you had to set right. It runs the same way as the Setup Optimizer.
4. Read the draft, change it if needed, and save it. It never replaces one of the same name.

"Open a Simple Draft" opens a draft put together from the recordings without a model. "Write from Nothing…" lets you write it all yourself.

**Your own and a project's extensions**

Select an item; the buttons are at the top of its details.

| Button | What it does |
|---|---|
| Edit | Changes the text. If the file was changed since you opened it, it is not saved and you are told |
| Disable, Enable | Changes `skillOverrides` for a skill, and `Agent(name)` in `permissions.deny` for a subagent: in `~/.claude/settings.json` for your own, in `.claude/settings.local.json` for a project's. There is no setting that turns off one command or one rule |
| Delete | Moves it to the Trash, a skill with its whole folder. Of a link, only the link |
| More → Copy To, Move To | Between your own and a project's, or between projects |

Only the one value in a settings file changes. The file as it was is kept in `~/.ccrec/backups/`.

**Plugins**

Select the heading of a plugin in the list, or click "Plugins…". You can enable, disable, update and uninstall plugins, search for and install them, add and remove marketplaces, and turn automatic updates of a marketplace on or off. "Update All…" checks the marketplaces and then updates everything. A plugin that asks for values has "Options…"; what you type goes to `claude` on its standard input, and the app does not keep it. This uses the `claude` command.

A plugin is handled as a whole: one skill of it cannot be turned off alone. What comes with Claude Code, is synced from claude.ai or is managed by an organization cannot be changed here. A plugin can run programs with your rights, so install only what you trust.

**Sharing them as a package**

1. Click "Package…" and choose the skills, commands and subagents to put in.
2. Give it a name, a description, a version and a folder.
3. Lines that may hold a secret, paths of this Mac and email addresses are listed, and you have to confirm them first. The check does not find everything, so read the files before you share them. `.env` files, key files and links are left out.
4. Click "Make". You get a folder with the plugin and a marketplace definition, and a ZIP. The result of `claude plugin validate` is shown too.

Put the folder into a Git repository, and others can use it with `/plugin marketplace add <owner>/<repository>` and `/plugin install <name>@<marketplace>`. The app itself publishes and uploads nothing. Made again in the same folder, the version goes up by one and the other plugins there stay. Claude Code's plugins cannot carry rules or `CLAUDE.md` files.

## 4. Looking from the command line

### Sessions

```bash
ccrec sessions                  # your sessions, newest first, 30 of them
ccrec sessions --limit 100
ccrec sessions --account emp-bob
ccrec sessions --day 20261007   # the organization's sessions that started that day
```

```
2026-10-08 16:13  a1a1a1a1-0000-4000-8000-999999999999  emp-alice  claude-opus-5-5  Fix paging in the order list
2026-10-08 15:03  a1a1a1a1-0000-4000-8000-999999999998  emp-alice  claude-opus-5-5  Fix the payment API timeout
```

From the left: when it started, the session id, the account, the model it last used, the title. The other commands take this session id. The day given to `--day` is in UTC.

### What was said and done

```bash
ccrec show <session-id>                          # the beginning of each record
ccrec show <session-id> --kind user_prompt,assistant_text
ccrec show <session-id> --full                   # all of each text
ccrec show <session-id> --json
```

```
--- [main] user_prompt  line 2.0  2026-10-08 16:13  218 bytes
Paging in the order list is broken: every page after the first shows the same orders. Please fix it.
--- [main] tool_use Read  line 3.0  2026-10-08 16:13  61 bytes  claude-opus-5-5  in=24 out=160 cache read=48000 write=1500
```

The kinds `--kind` takes include `user_prompt`, `assistant_text`, `thinking`, `tool_use`, `tool_result`, `system_prompt`, `tool_definitions`, `context`, `system`, `cost`, `pr_link` and `mcp_meta`.

### A session, summed up

```bash
ccrec summary <session-id>
ccrec summary <session-id> --json
```

```
title                 Fix paging in the order list
cost usd              $2.84 (as Claude Code last wrote it down)
api duration          3m06s
lines added           38
prompts               2
turns                 2
turn duration         4m13s
stop reasons          end_turn 2, tool_use 5
pull requests         https://github.com/example/web-shop/pull/128

tool   calls  errors
Bash       3       1
Edit       1       0
Read       1       0
```

(Some lines are left out here.) A table of usage per model follows.

### Usage

```bash
ccrec usage                     # the total of your 30 latest sessions
ccrec usage <session-id>...     # those sessions
ccrec usage --day 20261007      # the organization's sessions of that day
ccrec usage --json
```

```
account    model              messages        input       output     thinking     cache read    cache write    web
emp-alice  claude-haiku-4-5         14          420        6,834            0        239,190         13,668      0
emp-alice  claude-opus-5-5          33          876       54,967        2,280      2,705,645        130,994      0
emp-alice  claude-sonnet-5-5         4          120       12,000            0        420,000         24,000      0
total      5 sessions               51        1,416       73,801        2,280      3,364,835        168,662      0
```

`messages` is the number of API messages; `web` is web searches and fetches together.

### Exporting as Markdown

```bash
ccrec export <session-id>                        # into this directory
ccrec export <session-id>... --out exports/      # one file each, into exports/
ccrec export <session-id> --out talk.md --lang ja
ccrec export <session-id> --out - --no-tools     # to the terminal, prompts and answers only
```

The prompts and the answers come in order, under a heading for each speaker. Tool calls, with what they returned, and thinking are folded under the answer they belong to (`<details>`, which GitHub and most Markdown viewers show folded); `--no-tools` and `--no-thinking` leave them out. Each tool input and result is kept up to 20,000 characters; `--max-output <n>` changes that, and 0 keeps everything. An image or a PDF a tool returned is named rather than included. The system prompt, tool definitions and attachments are left out. The text is as recorded, so what the recorder masked stays masked. `--lang ja` writes the labels in Japanese.

### Reviewing your prompts with Claude

This repository is also a Claude Code plugin, `ccrec`, with one skill, `prompt-coach`, that reads your recordings and tells you how to prompt better. It looks at token use and the models used, how the tools were used, and where Claude wavered or took something back, and traces each to what the prompts left out: what "done" means, the scope, the error itself. Each finding comes with the moment it happened, a rewrite, and why the rewrite works.

Install it as a Claude Code plugin, in Claude Code (2.1.275 or later):

```text
/plugin install ccrec --marketplace wfukatsu/claude-code-recorder
```

On an older Claude Code, add the marketplace first: `/plugin marketplace add wfukatsu/claude-code-recorder`, then `/plugin install ccrec@claude-code-recorder`. The skill reads through the `ccrec` you installed with npm, so install and set that up first. Without the plugin, a link to the skill in the installed package works too:

```bash
ln -s "$(npm root -g)/claude-code-recorder/skills/prompt-coach" ~/.claude/skills/prompt-coach
```

Run it as `/ccrec:prompt-coach` (or `/prompt-coach` when linked), or ask Claude Code something like "review my prompts". Two optional arguments say what to review and from when:

| Argument | Values |
|---|---|
| What | `current` (this session), `all` (all your sessions), or a session id |
| From when | `last` (since the last review of the same target), `7d`, `30d`, `whole` (the whole session), or a date `YYYY-MM-DD` |

What is not given is asked first, with these defaults: this session; since the last review of it, or with none, the whole session (for all sessions, the last 7 days).

#### How it works

A script does the counting; Claude does the judging and the writing. What the script counts is never a finding by itself: only what Claude has checked against the recordings goes into the report.

1. **Settling what and from when**: whatever the arguments leave open is asked. Before asking, the skill looks for the last review of the same target; if there is one, "since the last review" is the default.
2. **Counting**: `scripts/analyze.mjs` reads the recordings through `ccrec sessions`, `ccrec summary` and `ccrec show --json --full`, and counts without judging.
   - It takes the prompts you typed, sets aside approvals and acknowledgements ("OK", "go ahead"), and checks whether each remaining **work prompt** says what "done" means, sets a limit or scope, and names what to work on (a path, a URL, code, a paste). Slash command invocations and system notices are not counted: nobody typed them.
   - It raises **flags** where something looks worth reading. Each flag has a type, an aspect, a severity, and excerpts of the records it rests on (300 characters each, at most two of a type per session). The types are listed below.
   - Given a period, it counts only what happened in it. A session that began earlier contributes only its prompts and tool calls from within the period.
   - Credentials in prompts are already masked in what it writes out.
3. **Judging**: Claude reads the skill's rubric (`references/rubric.md`) and checks the flags one by one. For each type, the rubric says what it means, **when it is not a problem**, what to change in the prompt, and why that helps. A flag that is not a problem is dropped — an improvement loop run on purpose, a retry while waiting on CI, a document that explains prompt injection rather than attempting it. When an excerpt is not enough, Claude reads around it with `ccrec export` or `ccrec show`. Claude's own wavering or wasted tool calls are followed back to what in the prompt would have prevented them; problems unrelated to the prompt, such as API errors, go under "For reference".
4. **Writing**: the suggestions are cut down to 5–8, most effective first, with 1–3 things done well. Before finishing, Claude checks that each quote belongs to the session and time it is attributed to, that the numbers match the analysis, and that no secret value is left.
5. **Keeping**: `scripts/history.mjs` keeps how often each finding came up (as a share of work prompts, per 10 of them, or per session) and the findings the report made, in `~/.ccrec/prompt-coach/runs/`. The next review of the same target compares against this: down by 25% or more is "improved", up by 25% or more is "worse". With fewer than 5 work prompts (or, for all sessions, fewer than 2 sessions) it does not compare and says there was too little to judge.

The types of flag:

| Aspect | Type | What it finds |
|---|---|---|
| Security | `secret-in-prompt` | Credentials in a prompt or paste (including ones masked when recorded) |
| | `confidential-in-prompt` | A "confidential" marking, card numbers, many email addresses |
| | `injection-suspected` | Text in a tool result or paste posing as an instruction to Claude |
| Instructions | `missing-criteria` / `missing-constraint` / `missing-target` | Work prompts without what "done" means, a limit or scope, or what to work on |
| | `user-correction` | "No, that's not it" — a prompt that corrects the previous one |
| | `vague-wording` | "Make it nice", "fix it" — words that leave the standard to Claude |
| | `trouble-without-evidence` | A problem reported without the error text or the file |
| | `short-prompt-big-task` | A prompt under 40 characters naming no target, followed by 15 or more tool calls |
| | `repeated-prompt` | Nearly the same prompt sent again |
| | `clarification-asked` | Claude asked a question before working |
| Reasoning | `retraction` | Claude took something back or apologised |
| | `interrupted` | The work was stopped midway |
| | `api-errors` | Errors from the API |
| Tools | `repeated-call` / `retry-after-error` | The same call repeated with nothing changed, or a failed call repeated as is |
| | `tool-error-rate` | A tool called 5 times or more failed 20% of the time or more |
| | `shell-for-builtin` / `large-results` | Files read or searched through the shell; a very large result entered the conversation |
| | `tool-denials` | Many calls denied by permissions |
| Model | `context-compacted` / `long-context` | The conversation was compacted, or one answer read more than 300,000 tokens of context |
| | `heavy-model-for-lookup` | A top-tier sub-agent did nothing but read and search |
| | `low-cache-hit` / `high-thinking-share` | Little was read from the cache; most of the output was thinking |

#### What you get

When it finishes, the conversation shows only the report's path and the gist: how many security findings and the most severe, what improved since the last review, and the top three suggestions. The full report is written to `~/.ccrec/prompt-coach/reports/prompt-review-<date>.md`.

The report is laid out as:

1. **Summary**: one sentence each on security, what improved, the change that would help most, and a habit worth keeping.
2. **Security**, always there: credentials put into prompts, named by kind and masked (`ghp_****`; a `[REDACTED]` ccrec put in when recording counts too, since the value was sent to Claude before it was masked), confidential material (a "confidential" marking, card numbers, lists of email addresses), and text in tool results or pastes that tried to steer Claude — "ignore the previous instructions", "do not tell the user" — with where it came from and what Claude answered next. Found in a session that ran with permissions bypassed, it is the most severe. If nothing is found, it says so; a flag judged a false positive is listed with the reason.
3. **Since the last review**: a table of its findings, how often each came up then and now, and whether it improved; an improvement in what prompts carry comes with a prompt of yours that now does.
4. **In numbers**: only the numbers the judgement used — output tokens by model, how well the cache worked, how many work prompts there were and how many said what "done" means, set a scope, or named a target.
5. **Suggestions**, from what happened in the period, each with:
   - **What happened**: the session's title, the time, a quote of the prompt, and what Claude did next
   - **What in the prompt led to it**
   - **A better way to put it**: a rewrite for that very moment
   - **Why it works**: the reason, in terms of how Claude goes about the work
6. **Done well**: ways of prompting worth keeping, with the session and quote they come from.
7. **For reference**: things unrelated to the prompts, such as API errors or tool failures.
8. **Sessions reviewed**: date, title, prompts, tool calls, and output tokens of each.

A suggestion reads like this (a made-up example):

````markdown
### 1. Report a failure with the error itself

- **Aspect**: instructions
- **Came up**: 3 sessions, 4 times
- **Last review**: unchanged

**What happened**

Payment API retry fix (2026-10-21 14:05)

> The tests fail, fix it

Claude ran the tests three times and called Grep and Read 11 times looking for the logs before
it found the timeout setting at fault.

**What in the prompt led to it**

It did not say which test failed, or with what error.

**A better way to put it**

```text
PaymentRetryTest fails under npm test -- payment. The error is below.
<the full error>
Fix only the behaviour in src/payment/retry.ts; leave the tests as they are.
```

**Why it works**

Claude guesses causes from symptoms. Given the error itself, it can start from the file and line
in the stack trace instead of searching for the logs.
````

#### When nothing comes out

- **This session is not recorded yet**: the hook records a session each time an answer finishes. Choosing `current` in the first request of a new session leaves nothing to analyse.
- **No work prompts**: invoking `/ccrec:prompt-coach` does not count as a work prompt, so a session that has done nothing but reviews yields no findings about prompts. Pass the id of a session where work was done, or review `all 7d`.
- **Too little to compare**: the comparison with the last review needs 5 work prompts or more (for all sessions, 2 sessions or more); with fewer, it says there was too little to judge.
- **A false positive from the review itself**: when the skill reads its own rubric, which quotes examples of prompt injection, `injection-suspected` may be raised. The report treats it as one of the cases that are not a problem.
- To review the same thing each time, pass both arguments, as in `/ccrec:prompt-coach all 7d`; the questions are then skipped.

It reads through `ccrec` alone; nothing in the database changes. Reports go to `~/.ccrec/prompt-coach/reports/` and the record of each review to `~/.ccrec/prompt-coach/runs/`, both readable by you only, since they quote your prompts. Claude does not send the report to any outside service.

### Improving your Claude Code setup

The skill `setup-optimizer`, in the same plugin, looks for what you do, say and refuse again and again, compares it with how Claude Code is set up on this machine, and proposes changes with drafts. It needs the version of ccrec that has `ccrec optimize`.

```text
/ccrec:setup-optimizer [target] [period] [category]
```

| Argument | Values |
|---|---|
| Target | `all` (all your sessions), `project` (the current one), a project's folder, or a session id |
| Period | `last` (since the last run over the same target), `7d`, `30d`, a date (`2026-12-01`), or `whole` |
| Category | `all` (the default), `skills`, `instructions` (`CLAUDE.md` and rules), `hooks`, `agents`, `permissions` (and MCP servers) |

Without a target or a period it asks. Something has to come up 3 times, in 2 sessions or more, to be found, so 30 days show more than 7.

The report has, for each proposal, the mechanism and why it fits better than the others, quotes with the session and the time, an estimate of what it saves, what there is already, and a draft. The next run over the same target and category says what became of the last proposals. The skill changes nothing in your setup. Afterwards you can ask Claude to put a proposal in place.

Only what a person typed counts as a request. Prompts sent by programs, through the SDK or `claude -p`, are counted apart.

To see the analysis alone, without a model:

```bash
ccrec optimize                          # all your sessions, as JSON
ccrec optimize . --days 30              # this project, the last 30 days
ccrec optimize --category hooks --limit 5
```

The analysis quotes your prompts, with credentials masked. Reports go to `~/.ccrec/setup-optimizer/reports/` and the record of each run to `~/.ccrec/setup-optimizer/runs/`, both readable by you only.

In the macOS app, "Setup Optimizer" (`⌘8`) does the same:

1. Pick the target, the period and the category, and press "Find Proposals". It uses the API key or `claude -p` chosen under Settings → API Keys, as Prompt Coach does. The analysis, with quotes from prompts and a list of your setup, goes to the model.
2. Read the report in the preview or as raw text. "Copy" copies all of it.
3. Under "Drafts", copy a draft, or press "Save…" to write it to its file. The app asks first. A file that exists is never written over: the draft goes beside it, with `.proposed` at the end, for you to merge. Only Claude Code's own files (in a `.claude` folder, `CLAUDE.md`, `.mcp.json`) can be saved to.
4. "Delete…" deletes a report. The record of its run stays, for the next comparison.

## 5. Deleting recordings

### Deleting sessions by id

```bash
ccrec delete <session-id>...
```

### Deleting old ones together

```bash
ccrec delete --older-than 90d --dry-run   # only lists them; deletes nothing
ccrec delete --older-than 90d             # sessions with no activity for 90 days or more
ccrec delete --before 2026-07-01          # sessions whose activity stopped before that day began
```

```
2026-09-09 16:14  a1a1a1a1-0000-4000-8000-000000000046  Rework the order of search results
2026-09-09 10:09  a1a1a1a1-0000-4000-8000-000000000047  Fix garbled text in the CSV export
10 sessions of emp-alice last active before 2026-09-13 17:02; nothing deleted
```

Look at what `--dry-run` lists first, then run it without. It covers your own account; `--account <id>` changes that.

### What goes and what stays

| | |
|---|---|
| Goes | The session's row, its records, its usage, how far its files were read, and every content no other session uses |
| Stays | Content other sessions also use (a system prompt they share, for instance) |
| Stays | Claude Code's own transcripts (under `~/.claude/projects`) |

- **It cannot be undone.** No confirmation is asked on the command line, so check the session ids and the date.
- A session deleted by its id is not recorded by the hooks again. Importing it explicitly with `ccrec import` records it afresh from the start.
- The SQLite file does not shrink. The space freed is used again by later recordings. To remove the traces from the file as well, run `sqlite3 ~/.ccrec/ccrec.sqlite3 VACUUM`.
- Nothing deletes on a schedule. If you want that, run `ccrec delete --older-than 90d` from cron or the like.

## 6. Choosing what is not recorded

| To | Do this |
|---|---|
| Record nothing for a while | Start Claude Code with the environment variable `CCREC_DISABLE=1` |
| Leave a project out | Put an empty file named `.ccrec-ignore` at the top of the project |
| Leave thinking out | Set `"recordThinking": false` in `~/.ccrec/config.json` |
| Leave some kinds of record out | List them under `"exclude"` in `~/.ccrec/config.json` |

`.ccrec-ignore` applies wherever you work below the directory that holds it. A session it applied to once is not recorded to its end, even after it moves to another directory.

An example of `exclude`, leaving out what other hooks print. Where many hooks are installed, that can be close to half of all records.

```json
{ "recordThinking": true, "redact": true, "exclude": ["context/hook_success"] }
```

Settings take effect from the next recording. What is already recorded is not removed.

### Masking credentials

Before anything is stored, strings shaped like credentials are replaced with `[REDACTED]`: the tokens of major services, JWTs, private keys, a password inside a URL, the value of an `Authorization` header, an assignment such as `DB_PASSWORD=…`.

It prefers leaving something in over masking by mistake, so credentials of other shapes remain. **Treat the recordings as something that can contain source code and credentials the masking missed.** `~/.ccrec` is created readable and writable by its owner only.

## 7. Changing where it records

As first set up, it records into `~/.ccrec/ccrec.sqlite3` (SQLite). Rewriting `~/.ccrec/database.properties` changes that.

```properties
scalar.db.storage=jdbc
scalar.db.contact_points=jdbc:postgresql://db.example.com:5432/ccrec
scalar.db.username=ccrec
scalar.db.password=********
scalar.db.transaction_manager=consensus-commit
```

- The package works with SQLite and PostgreSQL as it comes. For MariaDB or MySQL, put the MariaDB driver's JAR in `~/.ccrec/drivers/`.
- For other databases, see the [reference](reference.md#changing-the-database).
- Changing where it records does not move what was recorded before.

To change where the data lives altogether, set the environment variable `CCREC_HOME` (`~/.ccrec` by default).

## 8. Updating and removing

### Updating to a new version

Install the new package the same way.

```bash
npm install -g ./claude-code-recorder-<new version>.tgz
ccrec doctor
```

- The hooks and what is recorded carry over as they are.
- When the database has gained columns or tables, they are added the first time it runs.
- If `ccrec ui` is running, stop it and start it again.
- When a new version records more, what was recorded before does not gain it. To get it, delete the session and bring it in again with `ccrec import`.

### Stopping recording

```bash
ccrec uninstall-hooks   # remove the hooks; other settings stay
```

What is recorded stays after the hooks are removed, and `ccrec ui` and `ccrec sessions` still show it.

### Removing it completely

```bash
ccrec uninstall-hooks
npm uninstall -g claude-code-recorder
rm -rf ~/.ccrec          # deletes everything that was recorded
```

## 9. When something goes wrong

Run `ccrec doctor` first. For each line that says `FAIL`:

| The line | Why | What to do |
|---|---|---|
| `Java 17 or later` | Java is missing or too old | Install Java 17 or later. To use a Java somewhere else, set the environment variable `CCREC_JAVA` to the path of `java` |
| `engine JAR` | The engine is not there | Install the package again |
| `ScalarDB configuration` | `database.properties` is missing, or its SQLite path is not absolute. On Windows, versions up to 1.5.0 wrote one that is read as relative, and recorded into a separate file in each working folder | If it is missing, run `ccrec init`. Otherwise write the path in `~/.ccrec/database.properties` with `/` (`jdbc:sqlite:C:/Users/alice/.ccrec/ccrec.sqlite3?busy_timeout=10000`), then record the earlier sessions again with `ccrec import` |
| `hooks installed` | The hooks are not installed | Run `ccrec install-hooks` |
| `queued sessions recorded` | A session has gone unrecorded for more than 10 minutes | Run `ccrec ingest`. If that does not help, look at the lines of `ingest.log` it prints |
| `queue entries readable` | A queue entry is broken | Look at `~/.ccrec/spool/*.json.bad`, and delete what is not needed |

### Common symptoms

**Nothing is recorded.**

- Check that `ccrec doctor` says `ok` for `hooks installed`.
- Check that there is no `.ccrec-ignore` in the project or above it, and that `CCREC_DISABLE=1` is not set.
- `~/.ccrec/logs/ingest.log` has when ingests were started and what they did. `~/.ccrec/logs/hook.err` has the hooks' errors.

**Recording stopped after Node.js was changed.**

The hooks remember where Node.js was when they were installed. After changing its version with nvm or the like, install `ccrec` again and run `ccrec install-hooks` once more.

**`ccrec ui` says "port 4127 is in use".**

`ccrec ui` is already running, or another program has that port. Stop the one that is running, or give another port: `ccrec ui --port 4200`.

**The browser says "Open the address that "ccrec ui" printed".**

The address you opened has no token. After `ccrec ui` is started again, the earlier address no longer works. Open the new one printed on the terminal.

**Deleting from the browser says "Another ccrec process is writing".**

A recording is running at that moment. Wait a few seconds and delete again.

**Usage or cost is empty.**

- The cost appears only when Claude Code wrote one down for the session. It does not for every session.
- A session recorded by an older version lacks what was added later. Delete it and bring it in again with `ccrec import` to get it.

## 10. Commands and files

### Commands

| Command | What it does |
|---|---|
| `ccrec init` | Creates `~/.ccrec` with a configuration for SQLite |
| `ccrec install-hooks [--project \| --settings <file>]` | Adds the recording hooks |
| `ccrec uninstall-hooks [--project \| --settings <file>]` | Removes them |
| `ccrec doctor` | Checks that everything is in place |
| `ccrec whoami` | Shows the account recordings are filed under |
| `ccrec import <file\|dir>...` | Records transcripts |
| `ccrec ingest` | Records what is left in the queue (normally automatic) |
| `ccrec ui [--port <n>] [--no-open]` | Opens the browser UI |
| `ccrec sessions [--limit <n>] [--account <id>] [--day <yyyymmdd> [--org <id>]] [--json]` | Lists sessions |
| `ccrec show <session-id> [--full] [--kind <kind,…>] [--json]` | Shows what was said and done |
| `ccrec summary <session-id> [--json]` | Sums a session up |
| `ccrec export <session-id>... [--out <dir\|file.md\|->] [--lang en\|ja] [--no-tools] [--no-thinking] [--max-output <n>]` | Writes the conversation as Markdown |
| `ccrec usage [<session-id>...] [--json]` | Usage per model |
| `ccrec optimize [all \| session:<id> \| <project dir>] [--days <n> \| --since <date>\|last] [--until <date>] [--category <c>] [--limit <n>] [--account <id>]` | Compares the recordings with your Claude Code setup, as JSON |
| `ccrec delete <session-id>...` | Deletes sessions |
| `ccrec delete --before <yyyy-mm-dd> \| --older-than <n>d [--dry-run] [--account <id>]` | Deletes old sessions together |
| `ccrec version` | Prints the version |
| `ccrec help` | Describes the commands |

### Environment variables

| Variable | Meaning |
|---|---|
| `CCREC_HOME` | Where the data lives (`~/.ccrec` by default) |
| `CCREC_ACCOUNT_ID` | The id of the account recordings are filed under. `CCREC_ACCOUNT_EMAIL`, `CCREC_ACCOUNT_NAME`, `CCREC_ORG_ID` and `CCREC_ORG_NAME` can be given too |
| `CCREC_DISABLE=1` | Record nothing |
| `CCREC_JAVA` | The `java` to use (by default `JAVA_HOME`, then `PATH`) |

### Files

| Where | What |
|---|---|
| `~/.ccrec/ccrec.sqlite3` | What was recorded (with SQLite) |
| `~/.ccrec/database.properties` | Where it records |
| `~/.ccrec/config.json` | The recording settings (`recordThinking`, `redact`, `exclude`, `localMcpServers`) |
| `~/.ccrec/spool/` | The requests the hooks leave, and their state |
| `~/.ccrec/logs/ingest.log` | When ingests were started and what they did |
| `~/.ccrec/logs/hook.err` | The hooks' errors |
| `~/.ccrec/drivers/` | Where further JDBC drivers go |
| `~/.ccrec/backups/` | Claude Code settings as they were before the macOS app changed them |
| `~/.ccrec/prompt-coach/`, `~/.ccrec/setup-optimizer/` | The reports of the two skills, and the record of each run |
| `~/.claude/settings.json` | Claude Code's settings; the hooks go here |
| `~/.claude/settings.json.ccrec-bak` | The settings as they were before the hooks |
