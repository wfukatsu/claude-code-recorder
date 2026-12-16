package dev.ccrec.optimize;

import com.fasterxml.jackson.core.JsonProcessingException;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ObjectNode;
import dev.ccrec.optimize.ShellCommand.Check;
import dev.ccrec.optimize.ShellCommand.Danger;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.EnumMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.regex.Pattern;

/** What always follows an edit, what must not happen, and what is always asked for at the end. */
final class HookCandidates {

  private static final ObjectMapper JSON = new ObjectMapper();
  private static final String EDITS = "Edit|Write|MultiEdit";
  /** How many steps after an edit a check still belongs to it. */
  private static final int SOON = 3;

  /** Files that are written by a tool or hold secrets. Also usable with {@code grep -E}. */
  static final String PROTECTED =
      "(^|/)(\\.env(\\.[A-Za-z0-9_-]+)?|package-lock\\.json|yarn\\.lock|pnpm-lock\\.yaml|Cargo\\.lock|poetry\\.lock|uv\\.lock|Gemfile\\.lock|composer\\.lock|go\\.sum|id_(rsa|ed25519)|[^/]+\\.(pem|key|p12))$";

  private static final Map<Check, Pattern> ASKED = new EnumMap<>(Check.class);

  static {
    ASKED.put(Check.TEST, Pattern.compile("(?i)\\btests?\\b|テスト"));
    ASKED.put(Check.LINT, Pattern.compile("(?i)\\blint|リント|静的解析"));
    ASKED.put(Check.FORMAT, Pattern.compile("(?i)\\bformat|フォーマット|整形"));
    ASKED.put(Check.TYPECHECK, Pattern.compile("(?i)type ?-?check|型チェック|型検査"));
    ASKED.put(Check.BUILD, Pattern.compile("(?i)\\b(build|compile)|ビルド|コンパイル"));
  }

  private record Run(Turn turn, ShellCommand command) {}

  private HookCandidates() {}

  static List<Candidate> of(Evidence evidence) {
    List<Candidate> found = new ArrayList<>();
    afterEdits(evidence, found);
    dangers(evidence, found);
    protectedFiles(evidence, found);
    atTheEnd(evidence, found);
    return found;
  }

  private static void afterEdits(Evidence evidence, List<Candidate> found) {
    Evidence.byProject(evidence.turns())
        .forEach(
            (project, turns) -> {
              Map<Check, List<Run>> runs = new EnumMap<>(Check.class);
              for (Turn turn : turns) {
                int edited = -1;
                for (int i = 0; i < turn.steps.size(); i++) {
                  Turn.Step step = turn.steps.get(i);
                  if (step.edits()) {
                    edited = i;
                  } else if (edited >= 0 && i - edited <= SOON) {
                    for (ShellCommand command : step.commands) {
                      Check check = command.check();
                      if (check != null && check != Check.BUILD) {
                        runs.computeIfAbsent(check, c -> new ArrayList<>()).add(new Run(turn, command));
                      }
                    }
                  }
                }
              }
              runs.forEach(
                  (check, list) -> {
                    List<Turn> from = list.stream().map(Run::turn).distinct().toList();
                    String command = command(list);
                    if (!evidence.repeated(from) || there(evidence, "PostToolUse", list, project) || there(evidence, "Stop", list, project)) {
                      return;
                    }
                    Candidate candidate =
                        new Candidate(Candidate.HOOKS, "post-tool-use", "Run " + command + " after each edit").from(from);
                    candidate.project = project.toString();
                    candidate.occurrences = list.size();
                    candidate.subject = command;
                    candidate.why =
                        "Claude ran it " + list.size() + " times right after an edit, in " + candidate.sessions.size()
                            + " sessions. A hook runs it every time, without a response of the model for it, and hands back only what failed.";
                    candidate.basis = "each run was a call of the model's own; how many tokens that took is not told apart from its other work";
                    from.forEach(turn -> candidate.seen(turn, turn.prompt == null ? command : turn.prompt));
                    if (check == Check.TEST) {
                      candidate.note("It runs after every edit: give it a test that takes seconds, or use a Stop hook instead.");
                    }
                    String script =
                        "cd \"$CLAUDE_PROJECT_DIR\" && out=$(" + command + " 2>&1) || { printf '%s\\n' \"$out\" | tail -n 40 >&2; exit 2; }";
                    candidate.draft(settings(evidence, project), "json", snippet("PostToolUse", EDITS, script, 120));
                    found.add(candidate);
                  });
            });
  }

  private static void dangers(Evidence evidence, List<Candidate> found) {
    for (Danger danger : ShellCommand.DANGERS) {
      List<Turn> from = new ArrayList<>();
      for (Turn turn : evidence.turns()) {
        if (turn.steps.stream().anyMatch(step -> objected(turn, step) && step.command != null && ShellCommand.dangers(step.command).contains(danger))) {
          from.add(turn);
        }
      }
      if (from.isEmpty()
          || evidence.setup().hooks().stream().anyMatch(hook -> hook.event().equals("PreToolUse") && guards(hook, danger))
          || !danger.rules().isEmpty() && danger.rules().stream().allMatch(rule -> evidence.setup().covering("deny", rule, null).isPresent())) {
        continue;
      }
      Candidate candidate = guard(evidence, found, "Guard against " + danger.name(), from);
      for (Turn turn : from) {
        turn.steps.stream()
            .filter(step -> step.command != null && ShellCommand.dangers(step.command).contains(danger))
            .findFirst()
            .ifPresent(step -> candidate.seen(turn, step.command));
      }
      String script =
          "jq -r '.tool_input.command // empty' | grep -Eq '" + danger.pattern() + "' && { echo 'Blocked: " + danger.name() + ". Ask the user first.' >&2; exit 2; } || exit 0";
      candidate.draft(settings(evidence, Evidence.project(from)), "json", snippet("PreToolUse", "Bash", script, 10));
    }
  }

  /** A hook of the person's own is written in its own way: one that names the command is taken for a guard. */
  private static boolean guards(SetupSnapshot.Hook hook, Danger danger) {
    return hook.command().contains(danger.pattern())
        || danger.rules().stream().map(rule -> rule.replaceAll("^Bash\\(|:\\*\\)$", "")).anyMatch(hook.command()::contains);
  }

  private static void protectedFiles(Evidence evidence, List<Candidate> found) {
    Pattern pattern = Pattern.compile(PROTECTED);
    List<Turn> from = new ArrayList<>();
    for (Turn turn : evidence.turns()) {
      if (turn.steps.stream().anyMatch(step -> step.edits() && step.file != null && objected(turn, step) && pattern.matcher(step.file).find())) {
        from.add(turn);
      }
    }
    boolean there =
        evidence.setup().hooks().stream()
            .anyMatch(hook -> hook.event().equals("PreToolUse") && (hook.matcher().contains("Edit") || hook.matcher().contains("Write")) && hook.command().contains("lock"));
    if (from.isEmpty() || there) {
      return;
    }
    Candidate candidate = guard(evidence, found, "Guard files that are not to be edited by hand", from);
    for (Turn turn : from) {
      turn.editedFiles().stream().filter(file -> pattern.matcher(file).find()).findFirst().ifPresent(file -> candidate.seen(turn, file));
    }
    String script =
        "jq -r '.tool_input.file_path // empty' | grep -Eq '" + PROTECTED + "' && { echo 'Blocked: lockfiles and files with secrets are not edited by hand.' >&2; exit 2; } || exit 0";
    candidate.draft(settings(evidence, Evidence.project(from)), "json", snippet("PreToolUse", EDITS, script, 10));
  }

  /** Refused, stopped or set right afterwards. */
  private static boolean objected(Turn turn, Turn.Step step) {
    return step.denied || turn.interrupted || turn.correctedBy != null;
  }

  private static Candidate guard(Evidence evidence, List<Candidate> found, String title, List<Turn> from) {
    Candidate candidate = new Candidate(Candidate.HOOKS, "pre-tool-use", title).from(from);
    Path project = Evidence.project(from);
    candidate.subject = title;
    candidate.project = project == null ? null : project.toString();
    candidate.why = from.size() + " times it was refused, stopped or followed by a correction. A hook stops it before it runs, whatever the permission mode.";
    for (Turn turn : from) {
      if (turn.correctedBy != null) {
        candidate.savedTurns++;
        candidate.savedTokens += turn.correctedBy.tokens;
        candidate.savedUsd += turn.correctedBy.costUsd;
      }
    }
    candidate.basis = "what the turns that followed to set it right took";
    candidate.note("The hook needs jq. Without it nothing is blocked, so try it once after adding it.");
    candidate.note("The correction that followed may have been about something else in the same turn: check the quotes.");
    found.add(candidate);
    return candidate;
  }

  /** The same check asked for again and again once the work is done. */
  private static void atTheEnd(Evidence evidence, List<Candidate> found) {
    List<Turn> requests = evidence.requests();
    Evidence.byProject(requests)
        .forEach(
            (project, turns) ->
                ASKED.forEach(
                    (check, asked) -> {
                      List<Run> list = new ArrayList<>();
                      for (Turn turn : turns) {
                        if (turn.prompt.length() <= 80 && asked.matcher(turn.prompt).find() && !turn.edited()) {
                          turn.steps.stream()
                              .flatMap(step -> step.commands.stream())
                              .filter(command -> command.check() == check)
                              .findFirst()
                              .ifPresent(command -> list.add(new Run(turn, command)));
                        }
                      }
                      List<Turn> from = list.stream().map(Run::turn).toList();
                      if (!evidence.repeated(from) || there(evidence, "Stop", list, project)) {
                        return;
                      }
                      String command = command(list);
                      Candidate candidate = new Candidate(Candidate.HOOKS, "stop", "Run " + command + " before Claude stops").from(from);
                      candidate.project = project.toString();
                      candidate.subject = command;
                      candidate.savedTurns = from.size();
                      candidate.savedTokens = candidate.tokens;
                      candidate.savedUsd = candidate.costUsd;
                      candidate.basis = "what the turns that asked only for this took";
                      candidate.why = "It was asked for " + from.size() + " times after the work was done. A Stop hook runs it, and has Claude go on when it fails.";
                      from.forEach(turn -> candidate.seen(turn, turn.prompt));
                      candidate.note("The hook needs jq, and runs at the end of every answer: keep it short.");
                      String script =
                          "[ \"$(jq -r '.stop_hook_active')\" = true ] && exit 0; cd \"$CLAUDE_PROJECT_DIR\" || exit 0; "
                              + "git diff --quiet HEAD 2>/dev/null && exit 0; out=$(" + command
                              + " 2>&1) || { printf '%s\\n' \"$out\" | tail -n 40 >&2; exit 2; }";
                      candidate.draft(settings(evidence, project), "json", snippet("Stop", null, script, 300));
                      found.add(candidate);
                    }));
  }

  private static boolean there(Evidence evidence, String event, List<Run> runs, Path project) {
    return evidence.setup().hooks().stream()
        .filter(hook -> hook.event().equals(event) && SetupSnapshot.reaches(hook.project(), project))
        .anyMatch(hook -> runs.stream().anyMatch(run -> hook.command().contains(run.command().key())));
  }

  /** As it was written when that was mostly the same, else the program with its subcommand. */
  private static String command(List<Run> runs) {
    List<String> texts = runs.stream().map(run -> run.command().text().replaceAll("\\s+\\d?>.*$", "").strip()).toList();
    String most = Evidence.most(texts);
    boolean usual = most.length() <= 120 && !most.contains("\n") && texts.stream().filter(most::equals).count() * 2 >= texts.size();
    return usual ? most : Evidence.most(runs.stream().map(run -> run.command().key()).toList());
  }

  private static String settings(Evidence evidence, Path project) {
    return evidence.folder(project).resolve("settings.json").toString();
  }

  private static String snippet(String event, String matcher, String command, int timeout) {
    ObjectNode root = JSON.createObjectNode();
    ObjectNode group = root.putObject("hooks").putArray(event).addObject();
    Optional.ofNullable(matcher).ifPresent(value -> group.put("matcher", value));
    group.putArray("hooks").addObject().put("type", "command").put("command", command).put("timeout", timeout);
    return pretty(root);
  }

  static String pretty(ObjectNode node) {
    try {
      return JSON.writerWithDefaultPrettyPrinter().writeValueAsString(node) + "\n";
    } catch (JsonProcessingException e) {
      throw new IllegalStateException(e);
    }
  }
}
