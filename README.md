<p><img src="docs/images/icon.svg" alt="" width="72" height="72" /></p>

# claude-code-recorder

English | [日本語](README.ja.md)

Records what happens in Claude Code, per account, into a database, and lets you look back at it in a browser or from the command line. The command is `ccrec`.

- **What it records**: prompts, responses, thinking, tool inputs and outputs, the system prompt, injected context, token usage and models, durations, the cost Claude Code itself writes down. Sub-agents and MCP tool calls are included.
- **How it records**: Claude Code's hooks record what is new after every response. Claude Code is never kept waiting, and nothing is recorded twice however often a transcript is read.
- **Where it records**: through [ScalarDB](https://scalardb.scalar-labs.com/), into SQLite on your machine at first. Replacing one configuration file points it at PostgreSQL or another database.
- **How you look at it**: `ccrec ui` shows the sessions, the conversations and usage charts in a browser, in English or Japanese. There is also a [macOS app](docs/app-guide.md).
- **Taking it elsewhere**: a session's conversation can be exported as a Markdown file, from the browser or with `ccrec export`.
- **Learning from it**: the `prompt-coach` skill that comes with it has Claude read your sessions and show how to prompt it better. The `setup-optimizer` skill finds what your Claude Code setup is missing, and drafts it.

In a browser:

![A session in the browser](docs/images/en/ui-session.jpg)

In the macOS app:

![The Sessions screen of the macOS app](docs/images/en/app-sessions.jpg)

## Documents

| Document | What is in it |
|---|---|
| [Manual](docs/manual.md) | Installing, daily use, the browser screens, deleting, troubleshooting |
| [Using the macOS app](docs/app-guide.md) | Installing and setting up the app, and every screen of it, with pictures |
| [Reference](docs/reference.md) | What is recorded and the tables, the settings in detail, changing the database, development and releases |

## Requirements

- Node.js 18 or later
- Java 17 or later (a runtime; the recording engine uses ScalarDB's Java API)

## Installing

Get the package from the GitHub release and install it with `npm install`. The package carries the built engine, so no JDK is needed.

```bash
gh release download --repo wfukatsu/claude-code-recorder --pattern '*.tgz'
npm install -g ./claude-code-recorder-1.7.0.tgz
```

It can also be installed straight from the repository. The engine is then built during the install, which needs JDK 17 or later and a network connection.

```bash
npm install -g github:wfukatsu/claude-code-recorder
```

It is not published to the npm registry.

There is also a macOS app, on the same release page. It carries its own Java, so it can record without anything else installed. It is not notarized by Apple, so macOS stops it the first time: see [Opening it the first time](docs/app-guide.md#opening-it-the-first-time).

## Getting started

```bash
ccrec init            # create ~/.ccrec, set up to record into SQLite
ccrec install-hooks   # add the recording hooks to Claude Code
ccrec doctor          # check that everything is in place
```

From here on, every response of Claude Code is recorded as it ends. What happened before the hooks were installed can be brought in with `ccrec import ~/.claude/projects/<project>/`.

```bash
ccrec ui              # look at it in a browser
```

## Commands

| Command | What it does |
|---|---|
| `ccrec init` / `install-hooks` / `uninstall-hooks` / `doctor` | Setting up and checking |
| `ccrec whoami` | Shows the account recordings are filed under |
| `ccrec import <file\|dir>...` | Records existing transcripts |
| `ccrec ui [--port <n>] [--no-open]` | Opens the browser UI |
| `ccrec sessions` | Lists sessions |
| `ccrec show <session-id>` | Shows what was said and done in a session |
| `ccrec summary <session-id>` | Sums a session up: cost, durations, turns, tools, usage |
| `ccrec export <session-id>...` | Writes the conversation as a Markdown file |
| `ccrec usage [<session-id>...]` | Token usage per model |
| `ccrec delete <session-id>...` | Deletes sessions |
| `ccrec delete --older-than <n>d [--dry-run]` | Deletes old sessions together |
| `ccrec version` / `help` | The version; the commands |

Options and sample output are in the [manual](docs/manual.md#4-looking-from-the-command-line).

## The browser screens

`ccrec ui` starts a server on this machine and opens a browser. Ctrl-C stops it.

| Screen | What you can do |
|---|---|
| Sessions | Filter by period, project and title. Select several and delete them |
| A session | Read the conversation, laid out. See what reached beyond this machine and Claude (web, shell, MCP) gathered by destination. See usage, calls per tool and details. Export it as Markdown. Delete it |
| Usage | See usage per day as a chart by model, and totals by model and by project |
| Status | Check the hooks, sessions not yet recorded, where it records, and the ingest log |

The server listens on `127.0.0.1` only and answers no request without the token it issues at each start. The address it prints carries that token: do not hand it to anyone.

## Reviewing your prompts with Claude

The `prompt-coach` skill reads your recordings and tells you how to prompt better. It looks at token use and the models used, how the tools were used, and where Claude wavered or took something back, and traces each to what the prompts left out: what "done" means, the scope, the error itself. Each finding comes with the moment it happened, a rewrite, and why the rewrite works.

Install it as a Claude Code plugin, in Claude Code (2.1.275 or later):

```text
/plugin install ccrec --marketplace wfukatsu/claude-code-recorder
```

On an older Claude Code, add the marketplace first: `/plugin marketplace add wfukatsu/claude-code-recorder`, then `/plugin install ccrec@claude-code-recorder`. The skill reads through the `ccrec` you installed with npm, so install and set that up first. Without the plugin, a link to the skill in the installed package works too:

```bash
ln -s "$(npm root -g)/claude-code-recorder/skills/prompt-coach" ~/.claude/skills/prompt-coach
```

Run it as a command, or ask Claude Code something like "review my prompts":

```text
/ccrec:prompt-coach                 # asks what to review, and from when
/ccrec:prompt-coach current last    # this session, since the last review of it
/ccrec:prompt-coach all 7d          # all your sessions, the last 7 days
```

Without arguments it asks first: this session (the default) or all of them, and from when — since the last review if there was one, otherwise the last 7 days. With a last review to compare with, the report says which of its findings improved, and the new suggestions come from what happened since. A **security** section comes first: credentials or confidential material put into prompts (shown masked, such as `ghp_****`), and text in tool results or pastes that tried to steer Claude (prompt injection), with what Claude did next.

It reads through `ccrec` alone, changing nothing in the database. Reports and the record of each review are kept in `~/.ccrec/prompt-coach/`, readable by you only, since they quote your prompts. How it works, with an example of the report, is in the [manual](docs/manual.md#reviewing-your-prompts-with-claude).

## Improving your Claude Code setup

The `setup-optimizer` skill comes with the same plugin. It compares your recordings with how Claude Code is set up, and proposes what would make repeated work unnecessary: Skills, lines for `CLAUDE.md` and rules, hooks, subagents, permissions, MCP servers. Each proposal comes with the sessions it was found in, why that mechanism fits, and a draft. It changes nothing in your setup itself.

```text
/ccrec:setup-optimizer                     # asks what to look at, and from when
/ccrec:setup-optimizer all 30d             # all your sessions, the last 30 days
/ccrec:setup-optimizer project last hooks  # this project, since the last run, hooks only
```

Reports are kept in `~/.ccrec/setup-optimizer/`, readable by you only. `ccrec optimize` prints the analysis alone, without a model. The macOS app has [a screen for it](docs/app-guide.md#setup-optimizer) too. More is in the [manual](docs/manual.md#improving-your-claude-code-setup).

## Choosing what is not recorded

| To | Do this |
|---|---|
| Record nothing for a while | Run `ccrec pause`, then `ccrec resume` (or the button in the macOS app's menu bar) |
| Leave one run of Claude Code out | Set the environment variable `CCREC_DISABLE=1` |
| Leave a project out | Put a file named `.ccrec-ignore` at the top of the project |
| Leave out thinking, or some kinds of record | Set `recordThinking` or `exclude` in `~/.ccrec/config.json` |

Before anything is stored, credentials of well-known shapes (the tokens of major services, private keys, a password inside a URL and so on) are replaced with `[REDACTED]`. It prefers leaving something in over masking by mistake, so credentials of other shapes remain.

## Cautions

- **Recordings contain source code, and credentials the masking missed.** `~/.ccrec` is created readable and writable by its owner only.
- **The account is what the machine says it is.** Gathering several people's recordings in one database needs something on the collecting side that authenticates the sender. That part — company-wide collection — is not in this tool yet.
- **Recording across a company presupposes that the employees are told, and that a retention period is agreed.**
- **SQLite is for one person's machine.** ScalarDB treats SQLite as a development and test store. Do not use it as the place several people's recordings are gathered.
- **It has not been tried on Windows, nor against a database other than SQLite.**

## Development

```bash
npm run build   # build engine/ with Gradle into lib/ccrec-engine.jar
npm test        # the Node tests, and the Java tests on a real ScalarDB over SQLite
npm pack        # make the package (.tgz)
```

The layout, the dependency versions and the release steps are in the [reference](docs/reference.md#development).

## License

Copyright 2026 Wataru Fukatsu (Scalar, Inc.)

[Apache License 2.0](LICENSE). The package bundles third-party libraries under their own licenses, listed in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
