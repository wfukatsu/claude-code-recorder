package dev.ccrec.optimize;

import dev.ccrec.extensions.ExtensionItem;
import dev.ccrec.extensions.ExtensionItem.Kind;
import dev.ccrec.extensions.ExtensionItem.Scope;
import dev.ccrec.optimize.Candidate.Action;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Collection;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.regex.Pattern;

/**
 * What had to be said or found out again and again, and the file it belongs in: the person's
 * {@code CLAUDE.md} when it was said in several projects, a rule with {@code paths} when it is about
 * one folder, else the project's {@code CLAUDE.md}.
 */
final class InstructionCandidates {

  /** A sentence that says how to work rather than what to do. */
  private static final Pattern DIRECTIVE =
      Pattern.compile(
          "(?i)\\b(always|never|don't|do not|must|make sure|instead of|without|only use|in (japanese|english))\\b"
              + "|しないで|しないこと|するな|必ず|常に|毎回|禁止|ではなく|日本語で|英語で|使ってください|使わない|(たら|てから)、?(実行|実装|修正|コミット|進めて)");

  private static final int FIRST_STEPS = 10;
  private static final int MOST_LINES = 8;
  /** Above this share of a project's corrections, a folder is where they come from. */
  private static final double CONCENTRATED = 0.5;

  private record Said(Turn turn, String sentence) {}

  private InstructionCandidates() {}

  static List<Candidate> of(Evidence evidence) {
    List<Candidate> found = new ArrayList<>();
    directives(evidence, found);
    folders(evidence, found);
    startReads(evidence, found);
    commands(evidence, found);
    if (evidence.setup().known()) {
      duplicates(evidence, found);
    }
    return found;
  }

  private static void directives(Evidence evidence, List<Candidate> found) {
    List<Said> said = new ArrayList<>();
    for (Turn turn : evidence.requests()) {
      if (turn.prompt.startsWith("/")) {
        continue;
      }
      Set<String> sentences = new LinkedHashSet<>();
      for (String part : turn.prompt.split("(?<=[。．！？!?])|(?<=\\.)\\s|\\n")) {
        String sentence = part.strip();
        if (sentence.length() >= 6 && sentence.length() <= 160 && DIRECTIVE.matcher(sentence).find()) {
          sentences.add(sentence);
        }
      }
      sentences.forEach(sentence -> said.add(new Said(turn, sentence)));
    }
    for (List<Said> group : Similarity.groups(said, Said::sentence)) {
      List<Turn> turns = group.stream().map(Said::turn).distinct().toList();
      if (!evidence.repeated(turns)) {
        continue;
      }
      // The whole of what was asked is work for a Skill; an instruction is what is said along with it.
      long alone = group.stream().filter(one -> !one.turn().corrects && one.sentence().length() * 10 >= one.turn().prompt.length() * 9).count();
      if (alone * 2 > group.size()) {
        continue;
      }
      String line = group.stream().map(Said::sentence).min(java.util.Comparator.comparingInt(String::length)).orElseThrow();
      Set<Path> projects = new LinkedHashSet<>(turns.stream().map(turn -> turn.project).filter(Objects::nonNull).toList());
      Path project = projects.size() == 1 ? projects.iterator().next() : null;
      Candidate candidate = new Candidate(Candidate.INSTRUCTIONS, "repeated-instruction", "Said " + turns.size() + " times: " + line).from(turns);
      candidate.subject = Similarity.normalized(line);
      for (Said one : group) {
        candidate.seen(one.turn(), one.sentence());
        if (one.turn().corrects) {
          candidate.savedTurns++;
          candidate.savedTokens += one.turn().tokens;
          candidate.savedUsd += one.turn().costUsd;
        }
      }
      candidate.basis = "what the turns that only set this right took";
      String folder = project == null ? null : folderOf(turns);
      if (folder != null) {
        candidate.why = "Said again and again, each time about files under " + folder + ". A rule with paths is read only when such a file is.";
        rule(evidence, candidate, project, folder, List.of(line));
      } else {
        candidate.why =
            project == null
                ? "The same was said in " + projects.size() + " projects, so it is how this person works, not how one project does."
                : "The same had to be said in " + candidate.sessions.size() + " sessions of this project.";
        file(evidence, candidate, project, List.of(line));
      }
      found.add(candidate);
    }
  }

  /** Corrections that all follow edits in one folder, though they do not say the same. */
  private static void folders(Evidence evidence, List<Candidate> found) {
    List<Turn> wrong = evidence.turns().stream().filter(turn -> turn.correctedBy != null && turn.edited()).toList();
    Evidence.byProject(wrong)
        .forEach(
            (project, turns) -> {
              Map<String, List<Turn>> folders = Evidence.under(turns, turn -> turn.editedFiles().stream().map(InstructionCandidates::folder).filter(Objects::nonNull).toList());
              for (Map.Entry<String, List<Turn>> entry : Evidence.mostFirst(folders)) {
                List<Turn> group = entry.getValue();
                if (!evidence.repeated(group) || group.size() < turns.size() * CONCENTRATED) {
                  break;
                }
                Candidate candidate =
                    new Candidate(Candidate.INSTRUCTIONS, "corrections-in-folder", group.size() + " corrections after edits under " + entry.getKey()).from(group);
                candidate.why =
                    group.size() + " of the project's " + turns.size() + " corrected edits were under " + entry.getKey()
                        + ". A rule with paths gives what was said there only when such a file is read.";
                List<String> lines = new ArrayList<>();
                for (Turn turn : group) {
                  candidate.seen(turn.correctedBy, turn.correctedBy.prompt);
                  candidate.savedTurns++;
                  candidate.savedTokens += turn.correctedBy.tokens;
                  candidate.savedUsd += turn.correctedBy.costUsd;
                  lines.add(turn.correctedBy.prompt);
                }
                candidate.basis = "what the turns that set these edits right took";
                rule(evidence, candidate, project, entry.getKey(), lines);
                found.add(candidate);
                break;
              }
            });
  }

  /** The folder of a project most of the turns edited in, or null when there is none. */
  private static String folderOf(List<Turn> turns) {
    Map<String, List<Turn>> folders =
        Evidence.under(turns, turn -> (turn.corrects ? about(turn) : turn.editedFiles()).stream().map(InstructionCandidates::folder).filter(Objects::nonNull).toList());
    return Evidence.mostFirst(folders).stream().findFirst().filter(entry -> entry.getValue().size() * 3 >= turns.size() * 2).map(Map.Entry::getKey).orElse(null);
  }

  /** What a correction is about: the edits of the turn it set right, when these are known, else its own. */
  private static Set<String> about(Turn correction) {
    Set<String> files = new LinkedHashSet<>(correction.editedFiles());
    if (correction.corrected != null) {
      files.addAll(correction.corrected.editedFiles());
    }
    return files;
  }

  /** Up to two folders deep; null for a file at the top, or outside the project. */
  private static String folder(String file) {
    if (file.startsWith("/") || file.startsWith("..") || file.startsWith(".claude/")) {
      return null;
    }
    String[] parts = file.split("/");
    return parts.length < 2 ? null : parts.length == 2 ? parts[0] : parts[0] + "/" + parts[1];
  }

  /** Files that many sessions began by reading. */
  private static void startReads(Evidence evidence, List<Candidate> found) {
    Map<String, List<Turn>> sessions = new LinkedHashMap<>();
    evidence.turns().forEach(turn -> sessions.computeIfAbsent(turn.session.sessionId(), s -> new ArrayList<>()).add(turn));
    Map<Path, Map<String, List<Turn>>> read = new LinkedHashMap<>();
    Map<Path, Map<String, Long>> bytes = new LinkedHashMap<>();
    for (List<Turn> turns : sessions.values()) {
      Set<String> seen = new LinkedHashSet<>();
      int steps = 0;
      for (Turn turn : turns) {
        for (Turn.Step step : turn.steps) {
          // What a Skill reads is the Skill's own doing.
          if (turn.project == null || turn.usedSkill() || ++steps > FIRST_STEPS) {
            continue;
          }
          if (step.tool.equals("Read") && step.file != null && !step.failed && !Evidence.PICTURE.matcher(step.file).find()) {
            String file = turn.relative(step.file);
            if (!file.startsWith("/") && !file.matches("(.*/)?(CLAUDE(\\.local)?\\.md|AGENTS\\.md)|\\.claude/.*") && seen.add(file)) {
              read.computeIfAbsent(turn.project, p -> new LinkedHashMap<>()).computeIfAbsent(file, f -> new ArrayList<>()).add(turn);
              bytes.computeIfAbsent(turn.project, p -> new LinkedHashMap<>()).merge(file, step.resultBytes, Long::sum);
            }
          }
        }
      }
    }
    read.forEach(
        (project, files) -> {
          List<Map.Entry<String, List<Turn>>> often =
              Evidence.mostFirst(files).stream()
                  .filter(entry -> evidence.repeated(entry.getValue()))
                  .filter(entry -> evidence.setup().mentions(entry.getKey(), project).isEmpty())
                  .limit(MOST_LINES)
                  .toList();
          if (often.isEmpty()) {
            return;
          }
          Set<Turn> turns = new LinkedHashSet<>();
          List<String> lines = new ArrayList<>();
          long saved = 0;
          for (Map.Entry<String, List<Turn>> entry : often) {
            turns.addAll(entry.getValue());
            saved += bytes.get(project).get(entry.getKey()) / 4;
            lines.add("`" + entry.getKey() + "`: read at the start of " + entry.getValue().size() + " sessions. Write here what they looked for in it.");
          }
          Candidate candidate =
              new Candidate(Candidate.INSTRUCTIONS, "read-at-start", often.size() + " files read at the start of most sessions in " + project.getFileName()).from(turns);
          candidate.tokens = saved;
          candidate.costUsd = 0;
          candidate.savedTokens = saved;
          candidate.basis = "what these reads brought into the context (4 bytes to a token); a summary in CLAUDE.md takes some of it back";
          candidate.why = "Sessions begin by reading the same files. What they need from them fits in a few lines that are there from the start.";
          turns.forEach(turn -> candidate.seen(turn, turn.prompt == null ? "" : turn.prompt));
          candidate.note("Summarize what is needed rather than import the whole file with @, which would be in the context of every session.");
          file(evidence, candidate, project, lines);
          found.add(candidate);
        });
  }

  /** How this project is built and tested, when sessions had to find it out. */
  private static void commands(Evidence evidence, List<Candidate> found) {
    Evidence.byProject(evidence.turns())
        .forEach(
            (project, turns) -> {
              List<String> lines = new ArrayList<>();
              Set<Turn> from = new LinkedHashSet<>();
              long failures = 0;
              for (ShellCommand.Check check : ShellCommand.Check.values()) {
                Map<String, List<Turn>> worked = Evidence.under(turns, turn -> keys(turn, check, false));
                List<Turn> failed = turns.stream().filter(turn -> !keys(turn, check, true).isEmpty()).toList();
                Optional<Map.Entry<String, List<Turn>>> most = Evidence.mostFirst(worked).stream().findFirst();
                if (most.isEmpty()
                    || !evidence.repeated(most.get().getValue())
                    || failed.size() < 2
                    || evidence.setup().mentions(most.get().getKey(), project).isPresent()) {
                  continue;
                }
                failures += failed.size();
                from.addAll(most.get().getValue());
                lines.add(label(check) + ": `" + most.get().getKey() + "`");
              }
              if (!lines.isEmpty()) {
                Candidate candidate =
                    new Candidate(Candidate.INSTRUCTIONS, "project-commands", "How to build and test " + project.getFileName() + " is not in CLAUDE.md").from(from);
                candidate.why = "These commands were run in many sessions, and " + failures + " runs of such commands failed. Written down, the right one is used at once.";
                from.forEach(turn -> candidate.seen(turn, turn.prompt == null ? "" : turn.prompt));
                candidate.note("A failure can also be the code's own: check what the failed runs were before counting on this.");
                file(evidence, candidate, project, lines);
                found.add(candidate);
              }
            });
  }

  private static List<String> keys(Turn turn, ShellCommand.Check check, boolean failed) {
    return turn.steps.stream()
        .filter(step -> step.failed == failed)
        .flatMap(step -> step.commands.stream())
        .filter(command -> command.check() == check)
        .map(ShellCommand::key)
        .toList();
  }

  private static String label(ShellCommand.Check check) {
    return switch (check) {
      case FORMAT -> "Format";
      case LINT -> "Lint";
      case TYPECHECK -> "Type check";
      case TEST -> "Test";
      case BUILD -> "Build";
    };
  }

  /** Lines for a CLAUDE.md; a change to it when it says as much already and that did not help. */
  private static void file(Evidence evidence, Candidate candidate, Path project, List<String> lines) {
    candidate.project = project == null ? null : project.toString();
    Path file = project == null ? evidence.config().resolve("CLAUDE.md") : claudeMd(evidence, project);
    said(evidence, lines, project)
        .ifPresent(
            there -> {
              candidate.action = Action.IMPROVE;
              candidate.existing = there.toString();
              candidate.note("It says much the same already and was not followed: make it shorter, more exact or more prominent, or enforce it with a hook.");
            });
    StringBuilder diff = new StringBuilder("--- a/CLAUDE.md\n+++ b/CLAUDE.md\n@@ to be added @@\n");
    lines(lines).forEach(line -> diff.append("+- ").append(line).append('\n'));
    candidate.draft(file.toString(), "diff", diff.toString());
  }

  private static Path claudeMd(Evidence evidence, Path project) {
    return evidence.setup().items(Kind.INSTRUCTIONS).stream()
        .filter(item -> project.equals(item.project()) && item.file().endsWith("CLAUDE.md") && item.importedBy() == null)
        .map(ExtensionItem::file)
        .min(java.util.Comparator.comparingInt(Path::getNameCount))
        .orElse(project.resolve("CLAUDE.md"));
  }

  private static void rule(Evidence evidence, Candidate candidate, Path project, String folder, List<String> lines) {
    candidate.project = project.toString();
    Optional<ExtensionItem> existing =
        evidence.setup().items(Kind.RULE).stream()
            .filter(item -> project.equals(item.project()))
            .filter(item -> item.paths().stream().anyMatch(path -> path.equals(folder + "/**") || path.startsWith(folder + "/")))
            .findFirst();
    String text = String.join("\n", lines(lines).stream().map(line -> "- " + line).toList()) + "\n";
    if (existing.isPresent()) {
      candidate.action = Action.IMPROVE;
      candidate.existing = existing.get().file().toString();
      candidate.draft(candidate.existing, "diff", "@@ to be added @@\n" + text.replaceAll("(?m)^(?=.)", "+"));
      return;
    }
    said(evidence, lines, project).ifPresent(there -> candidate.note("Much the same is in " + there + "; move it here rather than have it twice."));
    candidate.draft(
        project.resolve(".claude").resolve("rules").resolve(Evidence.slug(folder.replace('/', '-')) + ".md").toString(),
        "markdown",
        "---\npaths:\n  - " + Evidence.yaml(folder + "/**") + "\n---\n\n# " + folder + "\n\n" + text);
  }

  private static List<String> lines(Collection<String> lines) {
    return lines.stream().map(line -> Masking.quote(line, 200)).distinct().limit(MOST_LINES).toList();
  }

  /** Where much the same is said already. */
  private static Optional<Path> said(Evidence evidence, List<String> lines, Path project) {
    List<Set<String>> wanted = lines.stream().map(Similarity::grams).filter(grams -> grams.size() >= 5).toList();
    for (ExtensionItem item : evidence.setup().items()) {
      if (item.kind() != Kind.INSTRUCTIONS && item.kind() != Kind.RULE
          || item.scope() == Scope.PLUGIN
          || !SetupSnapshot.reaches(item.project(), project)) {
        continue;
      }
      for (String line : evidence.setup().instructions().getOrDefault(item.file(), "").split("\n")) {
        Set<String> grams = Similarity.grams(line);
        if (grams.size() >= 5 && wanted.stream().anyMatch(want -> Similarity.within(want, grams) >= 0.7)) {
          return Optional.of(item.file());
        }
      }
    }
    return Optional.empty();
  }

  /** Lines that both the person's own file and a project's have: the project's sessions read them twice. */
  private static void duplicates(Evidence evidence, List<Candidate> found) {
    Set<String> own = new LinkedHashSet<>();
    List<ExtensionItem> files = evidence.setup().items(Kind.INSTRUCTIONS);
    files.stream().filter(item -> item.scope() == Scope.PERSONAL).forEach(item -> own.addAll(longLines(evidence, item)));
    for (ExtensionItem item : files) {
      if (item.scope() != Scope.PROJECT) {
        continue;
      }
      List<String> twice = longLines(evidence, item).stream().filter(own::contains).toList();
      if (!twice.isEmpty()) {
        Candidate candidate = new Candidate(Candidate.INSTRUCTIONS, "duplicate-instructions", twice.size() + " lines are both in " + item.name() + " and in your own instructions");
        candidate.action = Action.CLEAN_UP;
        candidate.occurrences = twice.size();
        candidate.project = item.project().toString();
        candidate.existing = item.file().toString();
        candidate.why = "Sessions of this project read them twice. Keep them where they are needed: in the project's file when others work on it too.";
        StringBuilder diff = new StringBuilder("@@ to be removed @@\n");
        lines(twice).forEach(line -> diff.append('-').append(line).append('\n'));
        candidate.draft(item.file().toString(), "diff", diff.toString());
        found.add(candidate);
      }
    }
  }

  private static List<String> longLines(Evidence evidence, ExtensionItem item) {
    return evidence.setup().instructions().getOrDefault(item.file(), "").lines().map(String::strip).filter(line -> line.length() >= 20 && !line.startsWith("@")).toList();
  }
}
