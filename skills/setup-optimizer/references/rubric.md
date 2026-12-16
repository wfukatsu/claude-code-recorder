# Which mechanism, and when not

## Choosing

Ask in this order; the first that fits is the one.

| The finding | Goes in | Because |
|---|---|---|
| must happen, or must not, every time, and a command can tell | **hook** | it runs whatever the model decides; an instruction can be forgotten |
| a harmless call that is always approved, or one that must always be asked about | **permissions** | no model, no tokens |
| a fact or a preference every session needs, in one line | **CLAUDE.md** — the person's (`~/.claude`) when it holds in every project, else the project's | it is always in the context, and so always costs |
| the same, but only for some files | **`.claude/rules/*.md` with `paths`** | it is read only when such a file is |
| several steps, needed now and then | **Skill** | only its description is always there; the steps are read when it is called |
| much to read, little to bring back; or work a smaller model does | **subagent** | what it reads stays in a context of its own |
| a service that needs a sign-in, or typed calls | **MCP server** | but its tools take room in every session: a script called by a Skill is often enough |

An instruction that is there already and is not followed is not helped by saying it twice. Shorten
it, make it exact, or make it a hook.

## The kinds of candidates

| `kind` | Read it as | Not when |
|---|---|---|
| `repeated-prompt` | a task asked for again and again | the requests share words but not the work; a Skill or command did it under another name; it was one piece of work over several sessions |
| `repeated-sequence` | steps always taken together | it is only how any work goes (look, change, commit); `repeated-prompt` has the same turns |
| `corrected-skill` | steps missing from a Skill | the correction was about something else in that session |
| `duplicate-skill` | two Skills that compete | one is a link to the other, or they are for different projects |
| `unused-skills` | descriptions read for nothing | it is for a rare occasion; it was added lately |
| `repeated-instruction` | something to write down once | it belonged to that task only; CLAUDE.md says it in other words |
| `corrections-in-folder` | a rule this folder needs | the corrections have nothing in common but the place |
| `read-at-start` | facts every session looks up | the file is what the sessions worked on |
| `project-commands` | how to build and test | the failures were the code's own |
| `duplicate-instructions` | lines read twice | others work on the project and do not have the person's own file |
| `post-tool-use` | a check after each edit | it takes more than some seconds: then `stop`, or a pre-commit hook of git |
| `pre-tool-use` | a thing to block | it was refused once, for that moment only; a permission rule does as well |
| `stop` | a check before the end | sessions that only talk would run it too: keep the test for changes in the draft |
| `repeated-research`, `context-bloat` | reading to be done elsewhere | the main thread needed what it read, to change it; the built-in Explore agent does it |
| `heavy-model` | lookups for a small model | they came in the middle of work whose context was needed |
| `allow` | approvals to save | a rule lets more through than was seen; the permission mode does not ask anyway |
| `restrict` | loss to prevent | it only ever touched temporary files: then a narrower rule |
| `mcp-server` | a service worth a server or a script | the failures were wrong options: one line in CLAUDE.md is enough |
| `unused-mcp-servers` | tools loaded for nothing | it is for a rare occasion |

## Reading the numbers

- `roi.tokens` and `roi.costUsd` are what the turns **took**, not what would be saved.
- `savings` is the least that can be told from the recordings, by its `basis`. Zero means that it
  could not be told, not that there is nothing to save.
- The score ranks; it has no unit. Something refused once because it would have lost work can matter
  more than the top of the list.
- `comparison`: `gone` is a success only when `setup` now has what was proposed. Otherwise the work
  did not come up.
