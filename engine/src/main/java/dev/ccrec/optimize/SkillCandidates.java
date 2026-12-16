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
import java.util.Optional;
import java.util.Set;
import java.util.stream.Collectors;

/** Work done again and again without a Skill, Skills that had to be set right, and Skills nobody calls. */
final class SkillCandidates {

  private static final int SHORTEST = 3;
  private static final int LONGEST = 5;
  private static final int MOST = 12;
  private static final int RECIPE = 200;
  /** Steps of any work: they do not tell one task from another. */
  private static final java.util.regex.Pattern ANY_WORK =
      java.util.regex.Pattern.compile(
          "Bash\\((cat|head|tail|grep|rg|find|ls|sed|awk|wc|jq|python3?|node|bash|sh|zsh|mkdir|rm|cp|mv|chmod|touch|tee|test|printf|pwd|which|for|while|if|do|done|then|fi|else"
              + "|git (status|diff|log|show|add|branch|checkout|rev-parse))\\)");
  private static final double SAME_SUBJECT = 0.6;

  private SkillCandidates() {}

  static List<Candidate> of(Evidence evidence, boolean longPeriod) {
    List<Candidate> found = new ArrayList<>();
    Set<Turn> covered = new LinkedHashSet<>();
    prompts(evidence, found, covered);
    sequences(evidence, found, covered);
    corrected(evidence, found);
    if (evidence.setup().known()) {
      duplicates(evidence, found);
      if (longPeriod) {
        unused(evidence, found);
      }
    }
    return found;
  }

  private static void prompts(Evidence evidence, List<Candidate> found, Set<Turn> covered) {
    List<Turn> requests =
        evidence.requests().stream()
            .filter(turn -> !turn.usedSkill() && !turn.corrects && Similarity.normalized(turn.prompt).length() >= 6)
            .toList();
    for (List<Turn> group : Similarity.groups(requests, turn -> turn.prompt)) {
      if (!evidence.repeated(group) || AgentCandidates.looksUpMuch(group)) {
        continue;
      }
      // "Go on" and "how far are you?" are said alike and lead to other work each time. It is one
      // task when the same steps follow, or when the request itself is long enough to be a recipe.
      boolean recipe = group.stream().mapToInt(turn -> turn.prompt.length()).average().orElse(0) >= RECIPE;
      if (!recipe && usual(group).stream().noneMatch(SkillCandidates::telling)) {
        continue;
      }
      covered.addAll(group);
      List<String> prompts = group.stream().map(turn -> turn.prompt).toList();
      List<String> steps = usual(group);
      String name = Evidence.name(prompts, steps, "repeated-task-" + (found.size() + 1));
      Candidate candidate = candidate("repeated-prompt", "Skill for a request made " + group.size() + " times: " + prompts.get(0), group);
      candidate.why =
          "Much the same was asked for " + group.size() + " times in " + candidate.sessions.size()
              + " sessions, without a Skill. A Skill holds the steps once and is called by name or by what is asked.";
      group.forEach(turn -> candidate.seen(turn, turn.prompt));
      place(evidence, candidate, group, name, String.join(" ", prompts), prompts, steps);
      found.add(candidate);
    }
  }

  /** The same tools in the same order, where the prompts did not already tell it is the same work. */
  private static void sequences(Evidence evidence, List<Candidate> found, Set<Turn> covered) {
    List<Turn> turns = evidence.turns().stream().filter(turn -> !turn.usedSkill() && !covered.contains(turn)).toList();
    Map<List<String>, List<Turn>> runs = Evidence.under(turns, SkillCandidates::runs);
    List<Map.Entry<List<String>, List<Turn>>> repeated =
        runs.entrySet().stream()
            .filter(entry -> evidence.repeated(entry.getValue()))
            .sorted(
                java.util.Comparator.comparingInt((Map.Entry<List<String>, List<Turn>> entry) -> entry.getKey().size() * entry.getValue().size())
                    .reversed())
            .toList();
    List<Set<Turn>> taken = new ArrayList<>();
    for (Map.Entry<List<String>, List<Turn>> entry : repeated) {
      List<Turn> group = entry.getValue();
      // Parts of one longer run, and runs that overlap, are of the same turns: the first stands for them.
      if (taken.stream().anyMatch(other -> group.stream().filter(other::contains).count() * 2 >= group.size())) {
        continue;
      }
      if (taken.size() >= MOST) {
        break;
      }
      taken.add(new LinkedHashSet<>(group));
      List<String> steps = entry.getKey();
      Candidate candidate = candidate("repeated-sequence", "Skill for a sequence run " + group.size() + " times: " + String.join(" → ", steps), group);
      candidate.subject = String.join(" → ", steps);
      candidate.why =
          "The same steps in the same order in " + group.size() + " turns of " + candidate.sessions.size()
              + " sessions: " + String.join(" → ", steps) + ". A Skill, or a script it calls, does them in one go.";
      group.forEach(turn -> candidate.seen(turn, turn.prompt == null ? String.join(" → ", steps) : turn.prompt));
      List<String> prompts = group.stream().map(turn -> turn.prompt).filter(prompt -> prompt != null).toList();
      place(evidence, candidate, group, Evidence.name(List.of(), bash(steps), "repeated-steps-" + (found.size() + 1)), String.join(" ", steps), prompts, steps);
      found.add(candidate);
    }
  }

  /** Every run of steps in a turn that says something: reading and editing in turn is any work. */
  private static List<List<String>> runs(Turn turn) {
    List<String> keys = new ArrayList<>();
    for (Turn.Step step : turn.steps) {
      String key = step.key();
      if (key != null && (keys.isEmpty() || !keys.get(keys.size() - 1).equals(key))) {
        keys.add(key);
      }
    }
    List<List<String>> runs = new ArrayList<>();
    for (int length = SHORTEST; length <= LONGEST; length++) {
      for (int at = 0; at + length <= keys.size(); at++) {
        List<String> run = List.copyOf(keys.subList(at, at + length));
        long telling =
            run.stream()
                .filter(SkillCandidates::telling)
                .distinct()
                .count();
        if (telling >= 2) {
          runs.add(run);
        }
      }
    }
    return runs;
  }

  private static String plain(String step) {
    return step.startsWith("Bash(") ? step.substring(5, step.length() - 1) : step;
  }

  private static boolean telling(String step) {
    return step.startsWith("mcp__") || step.startsWith("Bash(") && !ANY_WORK.matcher(step).matches();
  }

  private static List<String> bash(List<String> steps) {
    return steps.stream().filter(step -> step.startsWith("Bash(")).distinct().toList();
  }

  private static Candidate candidate(String kind, String title, List<Turn> group) {
    Candidate candidate = new Candidate(Candidate.SKILLS, kind, title).from(group);
    redone(candidate, group);
    return candidate;
  }

  /** What was done over because the turn had to be set right: the least a Skill with the right steps saves. */
  private static void redone(Candidate candidate, Collection<Turn> group) {
    for (Turn turn : group) {
      if (turn.correctedBy != null) {
        candidate.savedTurns++;
        candidate.savedTokens += turn.correctedBy.tokens;
        candidate.savedUsd += turn.correctedBy.costUsd;
      }
    }
    candidate.basis = "what the turns that set this work right took; working out the steps anew each time is not in it";
  }

  /** New, or a change to the Skill that is about the same thing already. */
  private static void place(
      Evidence evidence, Candidate candidate, List<Turn> group, String name, String subject, List<String> prompts, List<String> steps) {
    Path project = Evidence.project(group);
    candidate.project = project == null ? null : project.toString();
    Optional<ExtensionItem> existing = about(evidence, subject, name, project);
    if (existing.isPresent()) {
      ExtensionItem item = existing.get();
      candidate.action = Action.IMPROVE;
      candidate.existing = item.file().toString();
      candidate.note(
          "The Skill " + item.name() + " is about the same thing and was not called in these turns: its description may not say when to use it.");
    }
    Path file = evidence.folder(project).resolve("skills").resolve(name).resolve("SKILL.md");
    String path = existing.map(item -> item.file().toString()).orElse(file.toString());
    candidate.draft(path, "markdown", draft(existing.map(ExtensionItem::name).orElse(name), prompts, steps, group));
  }

  private static Optional<ExtensionItem> about(Evidence evidence, String subject, String name, Path project) {
    Set<String> grams = Similarity.grams(subject);
    return evidence.setup().items().stream()
        .filter(item -> item.kind() == Kind.SKILL || item.kind() == Kind.COMMAND)
        .filter(item -> item.scope() != Scope.PLUGIN && SetupSnapshot.reaches(item.project(), project))
        .filter(
            item ->
                item.name().equals(name)
                    || item.description().length() >= 12
                        && Similarity.within(Similarity.grams(item.name() + " " + item.description()), grams) >= SAME_SUBJECT)
        .findFirst();
  }

  /** The steps at least half of the turns took, in the order they first came. */
  private static List<String> usual(List<Turn> group) {
    Map<String, Integer> turns = new LinkedHashMap<>();
    for (Turn turn : group) {
      turn.steps.stream().map(Turn.Step::key).filter(key -> key != null).distinct().forEach(key -> turns.merge(key, 1, Integer::sum));
    }
    return turns.entrySet().stream().filter(entry -> entry.getValue() * 2 >= group.size()).map(Map.Entry::getKey).limit(10).toList();
  }

  private static String draft(String name, List<String> prompts, List<String> steps, List<Turn> group) {
    List<String> asked = prompts.stream().map(prompt -> Masking.quote(prompt, 80)).distinct().limit(3).toList();
    StringBuilder text = new StringBuilder("---\n");
    text.append("name: ").append(name).append('\n');
    text.append("description: ")
        .append(
            Evidence.yaml(
                "Does the work of: " + String.join(" → ", steps.isEmpty() ? List.of(name) : steps.stream().map(SkillCandidates::plain).toList()) + "."
                    + (asked.isEmpty() ? "" : " Use when asked for: " + String.join(" / ", asked))))
        .append("\n---\n\n# ").append(name).append("\n\n## When to use\n\n");
    if (asked.isEmpty()) {
      text.append("- When this sequence is needed.\n");
    }
    asked.forEach(prompt -> text.append("- ").append(prompt).append('\n'));
    text.append("\n## Steps\n\n");
    int number = 1;
    for (String step : steps) {
      String command = written(step, group);
      text.append(number++).append(". ").append(command == null ? "Use " + step + "." : "Run `" + command + "`.").append('\n');
    }
    text.append(number).append(". Say what was done and what was checked.\n\n## Guardrails\n\n");
    List<String> corrections =
        group.stream()
            .filter(turn -> turn.correctedBy != null)
            .map(turn -> Masking.quote(turn.correctedBy.prompt, 160))
            .distinct()
            .limit(5)
            .toList();
    corrections.forEach(correction -> text.append("- Was set right before: ").append(correction).append('\n'));
    text.append("- Stop and report when a step fails; do not work around it.\n");
    text.append("- Ask before anything that cannot be undone or that leaves this machine.\n");
    return text.toString();
  }

  /** The command a step stands for, as it was most often written, or only its name when it was never the same. */
  private static String written(String step, Collection<Turn> group) {
    if (!step.startsWith("Bash(")) {
      return null;
    }
    List<String> texts =
        group.stream()
            .flatMap(turn -> turn.steps.stream())
            .filter(one -> step.equals(one.key()))
            .map(one -> one.commands.get(0).text())
            .toList();
    String most = Evidence.most(texts);
    boolean usual = most != null && most.length() <= 120 && !most.contains("\n") && texts.stream().filter(most::equals).count() * 2 >= texts.size();
    return usual ? most.replace("`", "'") : plain(step) + " …";
  }

  private static void corrected(Evidence evidence, List<Candidate> found) {
    List<Turn> turns = evidence.turns().stream().filter(turn -> turn.correctedBy != null).toList();
    Evidence.under(turns, turn -> turn.skills)
        .forEach(
            (skill, group) -> {
              Optional<ExtensionItem> item =
                  evidence.setup().items().stream()
                      .filter(one -> one.kind() == Kind.SKILL || one.kind() == Kind.COMMAND)
                      .filter(one -> skill.equals(one.name()) || skill.equals(one.otherName()))
                      .findFirst();
              if (skill.isEmpty() || group.size() < 2 || item.isEmpty() || item.get().scope() == Scope.PLUGIN) {
                return; // built in, a plugin's, or no longer there: not the person's to change
              }
              Candidate candidate = candidate("corrected-skill", "Improve the Skill " + skill + ", set right " + group.size() + " times", group);
              candidate.action = Action.IMPROVE;
              candidate.existing = item.get().file().toString();
              candidate.project = item.get().project() == null ? null : item.get().project().toString();
              candidate.why = "After it ran, the next prompt set its work right " + group.size() + " times. What was said belongs in its steps.";
              StringBuilder draft = new StringBuilder("## Guardrails\n\n");
              for (Turn turn : group) {
                candidate.seen(turn.correctedBy, turn.correctedBy.prompt);
                draft.append("- ").append(Masking.quote(turn.correctedBy.prompt, 200)).append('\n');
              }
              candidate.note("The draft is to be added to the file, not to replace it.");
              candidate.draft(item.get().file().toString(), "markdown", draft.toString());
              found.add(candidate);
            });
  }

  private static void duplicates(Evidence evidence, List<Candidate> found) {
    List<ExtensionItem> own = own(evidence);
    for (int i = 0; i < own.size(); i++) {
      for (int j = i + 1; j < own.size(); j++) {
        ExtensionItem a = own.get(i);
        ExtensionItem b = own.get(j);
        boolean together = a.project() == null || b.project() == null || a.project().equals(b.project());
        boolean alike =
            a.name().equals(b.name())
                || a.description().length() >= 30 && Similarity.alike(Similarity.grams(a.description()), Similarity.grams(b.description())) >= 0.8;
        if (together && alike) {
          Candidate candidate = new Candidate(Candidate.SKILLS, "duplicate-skill", "Two Skills for one thing: " + a.name() + " and " + b.name());
          candidate.action = Action.CLEAN_UP;
          candidate.subject = a.file() + " " + b.file();
          candidate.occurrences = 2;
          candidate.project = b.project() == null ? null : b.project().toString();
          candidate.existing = a.file() + "\n" + b.file();
          candidate.why = "Their names or descriptions are the same, so which one is used is left to chance. Keep one.";
          found.add(candidate);
        }
      }
    }
  }

  private static void unused(Evidence evidence, List<Candidate> found) {
    Set<Path> projects = evidence.turns().stream().map(turn -> turn.project).collect(Collectors.toSet());
    List<ExtensionItem> unused =
        own(evidence).stream()
            .filter(item -> item.project() == null || projects.contains(item.project()))
            .filter(item -> !evidence.totals().skills.containsKey(item.name()))
            .filter(item -> item.otherName() == null || !evidence.totals().skills.containsKey(item.otherName()))
            .toList();
    if (unused.isEmpty()) {
      return;
    }
    Candidate candidate = new Candidate(Candidate.SKILLS, "unused-skills", unused.size() + " Skills were not called in the period");
    candidate.action = Action.CLEAN_UP;
    candidate.occurrences = unused.size();
    candidate.existing = unused.stream().limit(40).map(item -> item.file().toString()).collect(Collectors.joining("\n"));
    candidate.why =
        "The descriptions of all Skills are in the context of every session. One that is never called costs that and takes attention from the others.";
    candidate.note("Only calls recorded in the period are seen. One kept for a rare occasion is worth keeping.");
    found.add(candidate);
  }

  private static List<ExtensionItem> own(Evidence evidence) {
    return evidence.setup().items(Kind.SKILL).stream().filter(item -> item.scope() != Scope.PLUGIN).toList();
  }
}
