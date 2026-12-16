package dev.ccrec.optimize;

import dev.ccrec.extensions.ExtensionItem;
import dev.ccrec.extensions.ExtensionItem.Kind;
import dev.ccrec.extensions.ExtensionItem.Scope;
import dev.ccrec.model.Pricing;
import dev.ccrec.optimize.Candidate.Action;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Collection;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;

/** Looking things up that filled the main thread's context, or that a lighter model would have done. */
final class AgentCandidates {

  private static final int MANY_LOOKUPS = 8;
  private static final long MUCH_READ = 60_000;
  /** After so many more responses, what was read has been paid for several times over. */
  private static final int CARRIED = 15;
  private static final int FEW_STEPS = 5;
  private static final int MANY_SMALL = 10;
  private static final long BYTES_PER_TOKEN = 4;

  private AgentCandidates() {}

  static boolean looksUpMuch(Turn turn) {
    return !turn.edited() && turn.lookups() >= MANY_LOOKUPS && turn.lookupBytes() >= MUCH_READ;
  }

  static boolean looksUpMuch(Collection<Turn> group) {
    return group.stream().filter(AgentCandidates::looksUpMuch).count() * 2 > group.size();
  }

  static List<Candidate> of(Evidence evidence) {
    List<Candidate> found = new ArrayList<>();
    Set<Turn> covered = new LinkedHashSet<>();
    List<Turn> requests = evidence.requests().stream().filter(turn -> !turn.usedSkill()).toList();

    for (List<Turn> group : Similarity.groups(requests, turn -> turn.prompt)) {
      if (evidence.repeated(group) && looksUpMuch(group)) {
        covered.addAll(group);
        List<String> prompts = group.stream().map(turn -> turn.prompt).toList();
        Candidate candidate = new Candidate(Candidate.AGENTS, "repeated-research", "Subagent for research asked for " + group.size() + " times: " + prompts.get(0));
        candidate.why =
            "The same kind of research, with many files read each time, ran in the main thread. A subagent reads them in a context of its own and returns only the answer.";
        add(evidence, found, candidate, group, Evidence.name(prompts, List.of(), "researcher-" + (found.size() + 1)), "sonnet");
      }
    }

    Evidence.byProject(requests)
        .forEach(
            (project, turns) -> {
              List<Turn> bloating =
                  turns.stream()
                      .filter(turn -> !covered.contains(turn) && turn.lookups() >= MANY_LOOKUPS && turn.lookupBytes() >= MUCH_READ)
                      .filter(turn -> turn.compactions > 0 || turn.responsesAfter >= CARRIED)
                      .toList();
              if (evidence.repeated(bloating)) {
                long compacted = bloating.stream().filter(turn -> turn.compactions > 0).count();
                Candidate candidate = new Candidate(Candidate.AGENTS, "context-bloat", "Subagent for exploring " + project.getFileName());
                candidate.why =
                    bloating.size() + " turns read much into the main thread, which then carried it along"
                        + (compacted == 0 ? "" : "; " + compacted + " of them ran into a compaction")
                        + ". A subagent that knows this repository returns the places that matter and keeps the rest to itself.";
                candidate.note("Claude Code has a built-in Explore agent. One of the project's own is worth it when it can say where things are.");
                add(evidence, found, candidate, bloating, Evidence.slug(project.getFileName() + "-explorer"), "sonnet");
              }
            });

    List<Turn> small =
        requests.stream()
            .filter(turn -> !covered.contains(turn) && heavy(turn.model()))
            .filter(turn -> !turn.steps.isEmpty() && turn.steps.size() <= FEW_STEPS && turn.steps.stream().allMatch(Turn.Step::looksUp))
            .toList();
    if (evidence.repeated(small, MANY_SMALL)) {
      Candidate candidate = new Candidate(Candidate.AGENTS, "heavy-model", "Lighter model for " + small.size() + " simple lookups");
      candidate.why =
          "A large model answered requests that took only a few reads or searches. A subagent on Haiku does these for a fraction of the price.";
      add(evidence, found, candidate, small, "quick-lookup", "haiku");
      saveByModel(candidate, small);
    }
    return found;
  }

  private static boolean heavy(String model) {
    return model != null && (model.contains("opus") || model.contains("fable") || model.contains("mythos"));
  }

  private static void add(Evidence evidence, List<Candidate> found, Candidate candidate, List<Turn> group, String name, String model) {
    candidate.from(group);
    Path project = Evidence.project(group);
    candidate.project = project == null ? null : project.toString();
    for (Turn turn : group) {
      candidate.seen(turn, turn.prompt);
      long carried = turn.lookupBytes() / BYTES_PER_TOKEN * turn.responsesAfter;
      candidate.savedTokens += carried;
      Optional<Pricing.Rate> rate = Pricing.rate(turn.model());
      candidate.savedUsd += rate.map(r -> carried * r.input() * Pricing.CACHE_READ / 1_000_000).orElse(0.0);
    }
    candidate.basis = "what was read (4 bytes to a token) × the responses that followed it in the main thread, at the price of a cache read";

    Set<String> subject = Similarity.grams(String.join(" ", group.stream().map(turn -> turn.prompt).limit(5).toList()));
    Optional<ExtensionItem> existing =
        evidence.setup().items(Kind.AGENT).stream()
            .filter(item -> item.scope() != Scope.PLUGIN && SetupSnapshot.reaches(item.project(), project))
            .filter(
                item ->
                    item.name().equals(name)
                        || item.description().length() >= 12 && Similarity.within(Similarity.grams(item.description()), subject) >= 0.6)
            .findFirst();
    existing.ifPresent(
        item -> {
          candidate.action = Action.IMPROVE;
          candidate.existing = item.file().toString();
          candidate.note("The agent " + item.name() + " is about the same thing and was not used here: say in its description when to use it.");
        });
    candidate.draft(
        existing.map(item -> item.file().toString()).orElse(evidence.folder(project).resolve("agents").resolve(name + ".md").toString()),
        "markdown",
        draft(existing.map(ExtensionItem::name).orElse(name), model, group, project, !candidate.kind.equals("context-bloat")));
    found.add(candidate);
  }

  private static void saveByModel(Candidate candidate, List<Turn> group) {
    candidate.savedTokens = 0;
    candidate.savedUsd = 0;
    double haiku = Pricing.rate("claude-haiku-5-5").map(Pricing.Rate::input).orElse(0.0);
    for (Turn turn : group) {
      double rate = Pricing.rate(turn.model()).map(Pricing.Rate::input).orElse(0.0);
      if (haiku > 0 && rate > haiku) {
        candidate.savedUsd += turn.costUsd * (1 - haiku / rate);
      }
    }
    candidate.basis = "the same tokens at Haiku's input price; handing the request over takes some of its own";
  }

  private static String draft(String name, String model, List<Turn> group, Path project, boolean alike) {
    Set<String> tools = new LinkedHashSet<>(List.of("Read", "Grep", "Glob"));
    for (Map.Entry<String, List<Turn>> tool :
        Evidence.under(group, turn -> turn.steps.stream().filter(Turn.Step::looksUp).map(step -> step.tool).toList()).entrySet()) {
      if (tool.getValue().size() * 3 >= group.size() && !tool.getKey().equals("LS")) {
        tools.add(tool.getKey());
      }
    }
    // Turns that only have in common that they read much were about other things each time.
    List<String> asked = alike ? group.stream().map(turn -> Masking.quote(turn.prompt, 80)).distinct().limit(3).toList() : List.of();
    List<String> read =
        Evidence.mostFirst(
                Evidence.under(
                    group,
                    turn -> turn.steps.stream().filter(step -> step.tool.equals("Read") && step.file != null && !Evidence.PICTURE.matcher(step.file).find()).map(step -> turn.relative(step.file)).toList()))
            .stream()
            .filter(entry -> entry.getValue().size() >= 2)
            .limit(8)
            .map(Map.Entry::getKey)
            .toList();
    StringBuilder text = new StringBuilder("---\nname: ").append(name).append("\ndescription: ");
    text.append(
        Evidence.yaml(
            "Read-only research" + (project == null ? "" : " in " + project.getFileName()) + ". Use it instead of reading many files in the main thread"
                + (asked.isEmpty() ? " to find where something is done or how it works." : ", for requests such as: " + String.join(" / ", asked))));
    text.append("\ntools: ").append(String.join(", ", tools)).append("\nmodel: ").append(model).append("\n---\n\n");
    text.append("You look things up and report. You change nothing.\n\n");
    if (!read.isEmpty()) {
      text.append("Start from what these questions needed before:\n\n");
      read.forEach(file -> text.append("- `").append(file).append("`\n"));
      text.append('\n');
    }
    text.append("1. Search first, and read only the parts that matter.\n");
    text.append("2. Answer the question in at most 20 lines, with `file:line` for each claim.\n");
    text.append("3. Quote only the lines the answer rests on; never return whole files.\n");
    text.append("4. Say what you did not find or did not check.\n");
    if (tools.contains("Bash")) {
      text.append("5. With Bash, only run commands that read.\n");
    }
    return text.toString();
  }
}
