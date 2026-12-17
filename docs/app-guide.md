# Using the macOS app

English | [日本語](app-guide.ja.md)

`CCRec.app` records what happens in Claude Code and lets you look back at it in a window and from the menu bar. This guide goes from installing it through every screen, with pictures.

For the command line and the browser, see the [manual](manual.md). What exactly is recorded is in the [reference](reference.md). The pictures show data made up for the purpose.

## Contents

| To | Read |
|---|---|
| Install it and start recording | [Installing](#installing), [The first setup](#the-first-setup) |
| Find your way around | [The window](#the-window) |
| Read past conversations | [Reading sessions](#reading-sessions) |
| See tokens and cost | [Usage](#usage) |
| See what was sent outside | [Network](#network) |
| Write better prompts | [Prompt Coach](#prompt-coach) |
| Tidy, make and share skills and plugins | [Extensions](#extensions) |
| Improve your Claude Code setup | [Setup Optimizer](#setup-optimizer) |
| Delete old recordings | [Database Purge](#database-purge) |
| Check that recording works | [Status](#status), [The menu bar](#the-menu-bar) |
| Change what is recorded and how the app behaves | [Settings](#settings) |

The app follows the language set under Settings → General.

## Installing

It needs macOS 14 or later. The Java it records with is inside the app, so neither Node.js nor Java has to be installed.

1. Download the `.dmg` from the [latest release](https://github.com/wfukatsu/claude-code-recorder/releases/latest): `arm64` for a Mac with Apple silicon, `x86_64` for an Intel Mac.
2. Open it and put `CCRec.app` into the Applications folder.
3. Open the app. macOS stops it the first time, as described below.

### Opening it the first time

The app is not notarized by Apple, so macOS says that it cannot check it for malicious software. Go on only when you downloaded it from the release page of this repository.

1. Close the warning with "Done". Do not choose "Move to Trash".
2. Open System Settings > Privacy & Security and scroll down to Security.
3. Click "Open Anyway" next to the message about CCRec. The button is there for about an hour after you tried to open the app.
4. Confirm, and enter your login password when asked.

From then on it opens as any other app. A new version may ask again. Apple describes the steps in [Open a Mac app from an unknown developer](https://support.apple.com/guide/mac-help/open-a-mac-app-from-an-unknown-developer-mh40616/mac).

## The first setup

The first time it opens, the app takes you through three steps.

<img src="images/en/app-setup.jpg" alt="The first setup: step 1 of 3, with the results of checking the environment" width="540" />

1. **Environment**: look at the three checks and click "Continue".
2. **Hooks**: click "Install Hooks Now". The recording hooks go into Claude Code's settings (`~/.claude/settings.json`), and everything from then on is recorded by itself. Your other settings stay as they are.
3. **History and CLI**: "Import All" brings in what happened before. "Install CLI" gives you the `ccrec` command in the terminal as well, if you want it. "Get Started" finishes.

If the hooks of the `ccrec` from npm are already installed, these steps do not appear, and the app shows the same recordings (`~/.ccrec`) right away. To open the steps again, click the wand, "Setup", at the top right of the window.

## The window

The sidebar switches between the screens. So does `⌘` with a number.

| Screen | Key | What it is for |
|---|---|---|
| Sessions | `⌘1` | Read, export and delete conversations |
| Usage | `⌘2` | Tokens and estimated cost by day, skill, model and project |
| Network | `⌘3` | Tool calls that reached outside, by destination |
| Prompt Coach | `⌘4` | Find out how to prompt better |
| Database Purge | `⌘5` | Delete a range of recordings |
| Status | `⌘6` | Check that recording works |
| Extensions | `⌘7` | See how skills and plugins are used; change, make and share them |
| Setup Optimizer | `⌘8` | Get proposals for your Claude Code setup |

- **Account**, at the bottom of the sidebar, chooses whose recordings are shown.
- **The icons at the top right** are Setup, Ingest Now, Refresh and Settings.

Other keys:

| Key | What it does |
|---|---|
| `⌘0` | Open the main window, or bring it to the front |
| `⌘R` | Ingest now |
| `⌘K` | Search the sessions |
| `⌘F` | Search in the open conversation |
| `⇧⌘E` | Export the open session as Markdown |
| `⌘,` | Open Settings |

## Reading sessions

![The Sessions screen: the list at the left, the conversation of the selected session at the right](images/en/app-sessions.jpg)

Select a session in the list, and its conversation appears at the right.

### Finding one

- Type part of a title or a project's name into the field above the list (`⌘K`).
- Choose a period and a project below it. The period starts at the last 30 days: widen it if something is missing.

### Reading it

The figures at the top are the number of prompts, the duration, output tokens, cost and so on. The tabs below them switch what is shown.

| Tab | What is in it |
|---|---|
| Conversation | Prompts, responses, tool calls and their results |
| Network | Calls that reached beyond this machine and Claude |
| Usage | Tokens per model |
| Tools | Calls and errors per tool |
| Details | The branch, Claude Code's version, lines changed and so on |

In the Conversation tab:

- "Newest" and "Oldest" set the order. To read it from the top as a conversation, choose "Oldest".
- "Prompts", "Responses", "Tools" and the others choose what is shown.
- Click a row to open or close it. "Raw" shows the characters as they were recorded.
- The result of a tool that failed has a red line at its left.

### Exporting and deleting

The buttons at the top right work on the session shown.

- **Coach**: [reviews the prompts](#prompt-coach) of this session alone.
- **Export Markdown**: saves the conversation as a Markdown file. You choose whether tool results and thinking go in.
- **Delete**: deletes the recording. **It cannot be undone.**

To delete several, click the checklist icon above the list and pick the rows.

## Usage

![The Usage screen: a bar chart by day, and totals by skill](images/en/app-usage.jpg)

Choose the period and what is measured (estimated cost, output tokens and so on) at the top right.

- **Daily by Model**: a bar a day, in a colour per model. A session's usage is counted on the day it started.
- **By Skill**: what each skill took. "Strict" counts responses for which Claude Code recorded the skill's name. "Inferred" adds responses worked out from what was around them. Untick "Include inferred" to leave those out.
- **By model and by project**: tables of totals, further down.

The estimated cost is worked out from Anthropic's list prices. It is not what you are billed.

## Network

![The Network screen: destinations, with the way out, sessions and calls of each](images/en/app-network.jpg)

What Claude Code sent beyond this machine and Claude, and where, across all sessions.

1. Choose a period.
2. Narrow it down with "Web", "Shell" and "MCP", or by typing a host name.
3. Click one of the short ids under a destination. That session opens on its Network tab, where you can read what was sent and what came back.

This is not a capture of the traffic. It is worked out from the tools' names, the addresses and the commands, so what a script does on its own is not seen. How it is worked out is in the [manual](manual.md#the-network-tab).

## Prompt Coach

![The Prompt Coach screen: target and period at the left, the report and the trend of findings at the right](images/en/app-coach.jpg)

Has a model read your recordings and report how you could prompt better.

1. Choose the target: "All Sessions" or "One Session".
2. Choose the period. "Since last review" lets you follow whether the last findings improved.
3. Click "Run Review".
4. Read the report at the right. Each finding comes with the moment it happened and a rewrite. "Copy" and "Reveal in Finder" let you take it elsewhere.

After two or more reviews, the chart at the top shows whether the findings are becoming rarer.

It uses an Anthropic API key or the `claude` command, whichever you choose under Settings → API Keys. **The analysis, with quotes from your prompts, goes to the model**, and the cost or the usage allowance is that of the one you chose.

The `prompt-coach` skill does the same inside Claude Code: see the [manual](manual.md#reviewing-your-prompts-with-claude).

## Extensions

Shows the skills, commands, subagents, rules, `CLAUDE.md` files and plugins Claude Code has, next to what the recordings show of their use. You can also change, make and share them here.

Before anything is done you see what it is done to, and the command that runs or the setting that is rewritten. Nothing changes until you agree. A running Claude Code sees the change after `/reload-plugins` or a restart.

### Finding what you do not use

![The To Review list: items with no recorded use, grouped by plugin and by your own setup](images/en/app-extensions.jpg)

1. "To Review" opens first: what is enabled, with no use recorded in the period. "Used" and "All" show the rest.
2. Items are grouped by plugin, your own setup, and projects. Click a triangle, or "Open All", to look inside. A plugin of which nothing at all was used is marked in orange.
3. Select a row, and its details appear at the right.

![The details of an extension: its state, recorded use, and the sessions that used it](images/en/app-extension-detail.jpg)

The details show where it is, how often and when it was last used, the estimated cost, and its text. Click one under "Sessions that used it" to open that conversation.

"No use recorded" is not "never used". Use from before ccrec was installed, or left out of the recording, is not known. What each state means is in the [reference](reference.md#extensions-of-claude-code).

### Turning off, editing and deleting

Your own and a project's items are changed with the buttons at the top of the details. "Disable…", for example, shows the setting it is going to rewrite.

<img src="images/en/app-extension-disable.jpg" alt="The confirmation before disabling, with the settings file and the change to it" width="500" />

| Button | What it does |
|---|---|
| Edit | Changes the text. If the file was changed since you opened it, it is not saved and you are told |
| Disable, Enable | Changes `skillOverrides` for a skill, and `Agent(name)` in `permissions.deny` for a subagent: in `~/.claude/settings.json` for your own, in `.claude/settings.local.json` for a project's. There is no setting that turns off one command or one rule |
| Delete | Moves it to the Trash, a skill with its whole folder. Of a link, only the link |
| More → Copy To, Move To | Between your own and a project's, or between projects |

Only the one value in a settings file changes. The file as it was is kept in `~/.ccrec/backups/`.

### Making one from past conversations

![Make an Extension: what was found in the recordings at the left, what you want at the right](images/en/app-extension-make.jpg)

1. Click "Make…". On the left is what the recordings of the last 90 days speak for: work you ask for again and again, and instructions you repeat.
2. Click "Ask for This" on one of them, or write what you want in your own words on the right.
3. Choose the kind (skill, command, subagent, rule) and where to save it, if you like.
4. Click "Write the Draft". A model writes it from your earlier prompts about the same thing, what was done then, and what you had to set right. Like [Prompt Coach](#prompt-coach), it uses an API key or `claude -p`. Your request, quotes of the prompts about it and a list of your setup go to the model, with credentials masked.

![Editing a draft: its kind, name and place, and the text of SKILL.md](images/en/app-extension-editor.jpg)

5. Read the draft, change it if needed, and click "Save". It never replaces one of the same name.

To do without a model, "Open a Simple Draft" opens one put together from the recordings, as in the picture above. "Write from Nothing…" lets you write it all yourself.

### Managing plugins

![Plugins and Marketplaces: the installed plugins, with their buttons](images/en/app-plugins.jpg)

"Plugins…" opens three tabs.

- **Installed**: enable, disable, update and uninstall. A plugin that asks for values also has "Options…"; what you type goes to `claude` on its standard input, and the app does not keep it.
- **Add**: search the marketplaces you have added, and install.
- **Marketplaces**: add and remove them, and turn their automatic updates on or off.

"Update All…" checks the marketplaces and then updates everything. All of this uses the `claude` command.

A plugin is handled as a whole: one skill of it cannot be turned off alone. What says "Managed by Claude Code, claude.ai or an organization" cannot be changed here. A plugin can run programs with your rights, so install only what you trust.

### Sharing them as a package

![Make a Package: what goes in at the left; name, description, version and folder at the right](images/en/app-package.jpg)

1. Click "Package…" and choose the skills, commands and subagents to put in.
2. Give it a name, a description, a version and a folder.
3. Lines that may hold a secret, paths of this Mac and email addresses are listed, and you have to confirm them first. The check does not find everything, so read the files before you share them. `.env` files, key files and links are left out.
4. Click "Make". You get a folder with the plugin and a marketplace definition, and a ZIP. The result of `claude plugin validate` is shown too.

Put the folder into a Git repository, and others can use it with these two commands.

```text
/plugin marketplace add <owner>/<repository>
/plugin install <name>@<marketplace>
```

The app itself publishes and uploads nothing. Made again in the same folder, the version goes up by one and the other plugins there stay. Claude Code's plugins cannot carry rules or `CLAUDE.md` files.

## Setup Optimizer

![The Setup Optimizer screen: target and period at the left, the report and its drafts at the right](images/en/app-optimizer.jpg)

Compares the recordings with your setup, and proposes skills, lines for `CLAUDE.md`, hooks, subagents and permissions, with drafts.

1. Choose the target (all, a project, a session), the period and the category. It looks for what comes up repeatedly, so about 30 days works well.
2. Click "Find Proposals". Like [Prompt Coach](#prompt-coach), it uses an API key or `claude -p`. Quotes from prompts and a list of your setup go to the model, with credentials masked.
3. Read the report at the right. Each proposal says why that mechanism fits, and what in the recordings speaks for it.
4. To take one, click "Save…" or "Edit and Save…" under "Drafts". The app asks before it writes.

"Save…" never writes over a file that exists: the draft goes beside it, with `.proposed` at the end, for you to merge. Only Claude Code's own files (in a `.claude` folder, `CLAUDE.md`, `.mcp.json`) can be saved to. "Delete…" deletes a report; the record of its run stays, for the next comparison.

## Database Purge

![The Database Purge screen: period, account and project](images/en/app-purge.jpg)

1. Choose the period: "Older than N days", "Date Range" or "All Time".
2. Choose the account and the project.
3. Click "Preview Matching Sessions" and look through the list. Nothing is deleted yet.
4. Click "Purge n Session(s)…" and confirm.

**It cannot be undone.** Claude Code's transcripts (`~/.claude/projects`) stay. With "Run SQLite VACUUM after purge…" ticked, the database file becomes smaller too.

## Status

![The Status screen: the checks at the top, the environment below](images/en/app-status.jpg)

From the top, the screen shows whether the hooks are installed, whether any session is waiting to be recorded, whether the queue can be read, and the state of the engine; then the environment, the sessions the hooks hold, and the ingest log. The buttons at the top right are Ingest Now and Refresh.

When the four checks are all green, recording works. Otherwise:

| What you see | What to do |
|---|---|
| The first check, the hooks, is not green | Click "Install" under Settings → Hooks. If you moved the app, click "Repair" there |
| Sessions are waiting to be recorded | Click Ingest Now |
| A new conversation does not appear | Click Refresh. A response is recorded when Claude Code finishes it |

If that does not help, look at the ingest log at the bottom, and at [When something goes wrong](manual.md#9-when-something-goes-wrong) in the manual.

## The menu bar

<img src="images/en/app-menubar.jpg" alt="The menu bar window: the state of the recording, today's usage, the latest sessions" width="320" />

Click the icon in the menu bar to do these without opening the window.

- See at the top whether it is recording. The button beside it pauses and resumes; see the note below.
- See today's cost, output tokens and number of sessions.
- Open one of the latest sessions.
- With the items below the list: ingest what is waiting, open the main window, open Settings, and quit.

With the main window closed, the app stays in the menu bar and recording goes on.

**About pausing**

- What you and Claude say while recording is paused is not recorded, also when you go on with the same session after resuming, and when you import it later. Claude Code's own transcript still has it.
- Two things still cover the whole session: the time it began, and the cost total that Claude Code itself writes into the transcript from time to time.
- It applies to every session on this Mac, with the hooks of the app and with those of the `ccrec` from npm alike. In the terminal, `ccrec pause` and `ccrec resume` are the same switch.
- Up to version 1.7.0, what was said during a pause was recorded once the session went on, and the hooks from npm did not pause. Update both the app and the `ccrec` from npm.

## Settings

<img src="images/en/app-settings.jpg" alt="The Recording tab of Settings: pausing, thinking, masking credentials and more" width="550" />

Opens with `⌘,`.

| Tab | What you can set |
|---|---|
| General | How the engine runs, launching at login, the language, the appearance, the Touch ID lock, installing the `ccrec` command |
| API Keys | What reviews and proposals run on (an API key or `claude -p`), and the model. An API key is kept in the macOS Keychain |
| Recording | Pausing, whether thinking is recorded, masking credentials, kinds to leave out, MCP servers not to count as network, projects not to record |
| Hooks | Installing, uninstalling and repairing Claude Code's hooks |
| Database | Where it records, opening its configuration file, VACUUM |
| Data | Importing past conversations, deleting old sessions together |

- **Changes in the Recording tab** are saved with "Save Settings". Only pausing and placing a `.ccrec-ignore` take effect at once.
- **The engine mode** has two choices. "Low Memory", the default, puts the engine to sleep some time after the window is closed. "Always Resident" keeps it running all the time.
- **Masking** covers credentials of known shapes only. Recordings may contain source code and credentials it missed, so on a shared Mac consider the Touch ID lock.

## Removing the app

1. Click "Uninstall" under Settings → Hooks. If you delete the app first, its hooks stay behind in Claude Code's settings. To keep recording with the `ccrec` from npm, run `ccrec install-hooks` in the terminal afterwards.
2. If you used "Install CLI", click "Uninstall" under Settings → General.
3. Quit the app and put `CCRec.app` into the Trash.

The recordings stay in `~/.ccrec`. To remove them too, delete that folder. It cannot be undone.
