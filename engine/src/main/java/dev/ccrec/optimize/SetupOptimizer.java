package dev.ccrec.optimize;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ArrayNode;
import com.fasterxml.jackson.databind.node.ObjectNode;
import dev.ccrec.cli.ActiveSessions;
import dev.ccrec.extensions.ExtensionInventory;
import dev.ccrec.extensions.ExtensionReport.Places;
import dev.ccrec.model.MessageRecord;
import dev.ccrec.model.SessionRecord;
import dev.ccrec.store.RecordStore;
import java.nio.file.Path;
import java.time.Instant;
import java.time.LocalDate;
import java.time.OffsetDateTime;
import java.time.ZoneId;
import java.time.format.DateTimeParseException;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.function.Predicate;
import java.util.function.UnaryOperator;

/**
 * Finds what the recordings say about how Claude Code should be set up: work that repeats, what had
 * to be said again, what is always run or refused — compared with what is set up now, each with a
 * draft. It counts and compares; what to make of it is left to the reader, or to a model.
 *
 * <p>It only reads, and every text it gives out is masked.
 */
public final class SetupOptimizer {

  private static final ObjectMapper JSON = new ObjectMapper();
  private static final int MAX_SESSIONS = 1000;
  private static final int MAX_CANDIDATES = 100;
  private static final int LISTED = 15;
  private static final int MOST_RELATED = 20;
  private static final int SHORTEST_RELATED = 10;
  private static final double RELATED = 0.2;
  /** Only over so long a time and so many sessions does not having been used mean much. */
  private static final long LONG_PERIOD_MS = 14 * 86_400_000L;
  private static final int MANY_SESSIONS = 10;

  /**
   * @param target {@code all}, {@code project} or {@code session}
   * @param project a folder in the project; for {@code project}
   * @param days back from now; not read when {@code since} is given
   * @param since a date or a time; {@code last} for the end of the last run kept for the same target,
   *     or all of {@code days} when there is none; or null
   * @param category one of {@link Candidate#CATEGORIES}, or {@code all}
   * @param ownAccount whether the recordings are of the person whose setup is on this machine
   * @param about what the person wants an extension for, to list the prompts that are about it; or null
   */
  public record Request(
      String target,
      String sessionId,
      String project,
      String accountId,
      Integer days,
      String since,
      String until,
      String category,
      int limit,
      boolean ownAccount,
      String about) {

    public Request(
        String target,
        String sessionId,
        String project,
        String accountId,
        Integer days,
        String since,
        String until,
        String category,
        int limit,
        boolean ownAccount) {
      this(target, sessionId, project, accountId, days, since, until, category, limit, ownAccount, null);
    }
  }

  private SetupOptimizer() {}

  /**
   * @param home ccrec's folder, where the runs before are kept; null to compare with none
   * @throws IllegalArgumentException when the request does not make sense, with what to tell the person
   */
  public static ObjectNode analyze(
      RecordStore store, Path home, Places places, Request request, UnaryOperator<List<MessageRecord>> orderer) {
    long now = System.currentTimeMillis();
    String target = request.target() == null ? "all" : request.target();
    String category = request.category() == null ? "all" : request.category();
    if (!category.equals("all") && !Candidate.CATEGORIES.contains(category)) {
      throw new IllegalArgumentException("unknown category: " + category + " (all, " + String.join(", ", Candidate.CATEGORIES) + ")");
    }
    JsonNode last = History.last(home, request, target, category);
    String from = request.since();
    if ("last".equals(from)) {
      from = last == null ? null : last.path("until").asText(null);
    }
    long since =
        from != null && !from.isBlank()
            ? time(from, false)
            : request.days() != null && request.days() > 0 ? now - request.days() * 86_400_000L : 0;
    long until = request.until() != null && !request.until().isBlank() ? time(request.until(), true) : now;

    Map<String, Path> projects = new HashMap<>();
    ActiveSessions active =
        ActiveSessions.of(store, request.accountId(), since, until, wanted(target, request, projects), MAX_SESSIONS);
    Turn.Totals totals = new Turn.Totals();
    List<Turn> turns = new ArrayList<>();
    for (SessionRecord session : active.sessions()) {
      turns.addAll(
          Turn.of(
              session, projectOf(session, projects), orderer.apply(store.messages(session.sessionId())), since, until, store::content, totals));
    }

    Set<Path> folders = new LinkedHashSet<>();
    for (SessionRecord session : active.sessions()) {
      Path project = projectOf(session, projects);
      if (project != null) {
        folders.add(project);
      }
    }
    SetupSnapshot setup = request.ownAccount() ? SetupSnapshot.read(places, folders) : SetupSnapshot.unknown();

    long first = active.sessions().stream().mapToLong(SessionRecord::startedAt).min().orElse(now);
    boolean longPeriod =
        !target.equals("session") && active.sessions().size() >= MANY_SESSIONS && until - Math.max(since, first) >= LONG_PERIOD_MS && !active.capped();
    Evidence evidence = new Evidence(turns, totals, setup, places.config(), target.equals("session") ? 1 : 2);
    List<Candidate> candidates = new ArrayList<>();
    if (wants(category, Candidate.SKILLS)) {
      candidates.addAll(SkillCandidates.of(evidence, longPeriod));
    }
    if (wants(category, Candidate.INSTRUCTIONS)) {
      candidates.addAll(InstructionCandidates.of(evidence));
    }
    if (wants(category, Candidate.HOOKS)) {
      candidates.addAll(HookCandidates.of(evidence));
    }
    if (wants(category, Candidate.AGENTS)) {
      candidates.addAll(AgentCandidates.of(evidence));
    }
    if (wants(category, Candidate.PERMISSIONS)) {
      candidates.addAll(PermissionCandidates.of(evidence, longPeriod));
    }
    candidates.sort(Comparator.comparingDouble(Candidate::score).reversed());

    ObjectNode node = JSON.createObjectNode();
    ObjectNode scope = node.putObject("scope");
    scope.put("target", target);
    scope.put("project", target.equals("project") ? request.project() : null);
    scope.put("sessionId", target.equals("session") ? request.sessionId() : null);
    scope.put("category", category);
    scope.put("since", since == 0 ? null : Instant.ofEpochMilli(since).toString());
    scope.put("until", Instant.ofEpochMilli(until).toString());
    scope.put("sessions", active.sessions().size());
    scope.put("capped", active.capped());
    node.set("totals", totals(turns));
    node.set("setup", setup.json());
    node.set("signals", signals(evidence));
    if (request.about() != null && !request.about().isBlank()) {
      node.set("related", related(turns, request.about()));
    }
    if (last != null) {
      node.set("comparison", History.compare(last, candidates, active.sessions().size()));
    }
    int limit = request.limit() <= 0 ? 30 : Math.min(request.limit(), MAX_CANDIDATES);
    node.put("candidatesFound", candidates.size());
    // Of all of them, for the next run to tell what is new.
    ArrayNode keys = node.putArray("candidateKeys");
    candidates.forEach(candidate -> keys.add(candidate.key()));
    ArrayNode list = node.putArray("candidates");
    Map<String, Integer> numbers = new HashMap<>();
    for (Candidate candidate : candidates.subList(0, Math.min(limit, candidates.size()))) {
      list.add(candidate.json(candidate.category + "-" + numbers.merge(candidate.category, 1, Integer::sum)));
    }
    return node;
  }

  /** What the person asked for before that is about the same, closest first, and what Claude then did. */
  private static ArrayNode related(List<Turn> turns, String about) {
    record Match(Turn turn, double score) {}
    Set<String> wanted = Similarity.grams(about);
    List<Match> matches = new ArrayList<>();
    for (Turn turn : turns) {
      if (turn.prompt == null || !turn.byPerson) {
        continue;
      }
      Set<String> grams = Similarity.grams(turn.prompt);
      // Next to nothing said is in anything: "yes" is about no subject.
      if (grams.size() >= SHORTEST_RELATED) {
        double score = Similarity.within(wanted, grams);
        if (score >= RELATED) {
          matches.add(new Match(turn, score));
        }
      }
    }
    matches.sort(
        Comparator.comparingDouble(Match::score).reversed().thenComparing(match -> match.turn().at, Comparator.reverseOrder()));
    ArrayNode list = JSON.createArrayNode();
    for (Match match : matches.subList(0, Math.min(MOST_RELATED, matches.size()))) {
      Turn turn = match.turn();
      ObjectNode one = list.addObject();
      one.put("sessionId", turn.session.sessionId());
      one.put("at", Instant.ofEpochMilli(turn.at).toString());
      one.put("project", turn.project == null ? null : turn.project.toString());
      one.put("prompt", Masking.quote(turn.prompt, 600));
      ArrayNode steps = one.putArray("steps");
      turn.steps.stream()
          .map(Turn.Step::key)
          .filter(Objects::nonNull)
          .distinct()
          .limit(LISTED)
          .forEach(key -> steps.add(Masking.quote(key, 80)));
      if (turn.correctedBy != null) {
        one.put("correctedBy", Masking.quote(turn.correctedBy.prompt, 300));
      }
    }
    return list;
  }

  private static boolean wants(String category, String one) {
    return category.equals("all") || category.equals(one);
  }

  private static Predicate<SessionRecord> wanted(String target, Request request, Map<String, Path> projects) {
    switch (target) {
      case "all":
        return session -> true;
      case "session":
        if (request.sessionId() == null || request.sessionId().isBlank()) {
          throw new IllegalArgumentException("the target session needs a session id");
        }
        return session -> session.sessionId().equals(request.sessionId());
      case "project":
        if (request.project() == null || request.project().isBlank()) {
          throw new IllegalArgumentException("the target project needs a path");
        }
        Path project = ExtensionInventory.projectOf(Path.of(request.project()).toAbsolutePath().normalize());
        return session -> {
          Path of = projectOf(session, projects);
          return of != null && of.startsWith(project);
        };
      default:
        throw new IllegalArgumentException("unknown target: " + target + " (all, project or session)");
    }
  }

  /** Looked up once for each folder: it goes up the file system. */
  private static Path projectOf(SessionRecord session, Map<String, Path> projects) {
    String folder = session.projectPath();
    if (folder == null || folder.isBlank()) {
      return null;
    }
    return projects.computeIfAbsent(folder, path -> ExtensionInventory.projectOf(Path.of(path)));
  }

  /** A day as a start is its first moment here, and as an end its last. */
  private static long time(String text, boolean end) {
    try {
      return Instant.parse(text).toEpochMilli();
    } catch (DateTimeParseException e) {
      try {
        return OffsetDateTime.parse(text).toInstant().toEpochMilli();
      } catch (DateTimeParseException e2) {
        try {
          LocalDate day = LocalDate.parse(text);
          return (end ? day.plusDays(1) : day).atStartOfDay(ZoneId.systemDefault()).toInstant().toEpochMilli() - (end ? 1 : 0);
        } catch (DateTimeParseException e3) {
          throw new IllegalArgumentException("not a date: " + text + " (2026-12-31 or 2026-12-31T09:00:00Z)");
        }
      }
    }
  }

  private static ObjectNode totals(List<Turn> turns) {
    ObjectNode node = JSON.createObjectNode();
    node.put("prompts", turns.stream().filter(turn -> turn.byPerson).count());
    node.put("promptsByPrograms", turns.stream().filter(turn -> turn.prompt != null && !turn.byPerson).count());
    node.put("corrections", turns.stream().filter(turn -> turn.correctedBy != null).count());
    node.put("interruptions", turns.stream().filter(turn -> turn.interrupted).count());
    node.put("toolCalls", turns.stream().mapToLong(turn -> turn.steps.size()).sum());
    node.put("failedToolCalls", turns.stream().flatMap(turn -> turn.steps.stream()).filter(step -> step.failed).count());
    node.put("compactions", turns.stream().mapToLong(turn -> turn.compactions).sum());
    node.put("tokens", turns.stream().mapToLong(turn -> turn.tokens).sum());
    node.put("cacheReadTokens", turns.stream().mapToLong(turn -> turn.cacheReadTokens).sum());
    node.put("costUsd", Candidate.rounded(turns.stream().mapToDouble(turn -> turn.costUsd).sum()));
    return node;
  }

  // ---- the numbers behind the candidates ------------------------------------------------------

  private static final class CommandCount {
    long calls;
    long failed;
    ShellCommand.Check check;
    boolean reads;
    final Set<String> sessions = new LinkedHashSet<>();
  }

  private static ObjectNode signals(Evidence evidence) {
    ObjectNode node = JSON.createObjectNode();
    Map<String, CommandCount> commands = new LinkedHashMap<>();
    Map<String, Integer> dangers = new LinkedHashMap<>();
    for (Turn turn : evidence.turns()) {
      for (Turn.Step step : turn.steps) {
        for (ShellCommand command : step.commands) {
          CommandCount count = commands.computeIfAbsent(command.key(), key -> new CommandCount());
          count.calls++;
          count.failed += step.failed ? 1 : 0;
          count.check = command.check();
          count.reads = command.reads();
          count.sessions.add(turn.session.sessionId());
        }
        if (step.command != null) {
          ShellCommand.dangers(step.command).forEach(danger -> dangers.merge(danger.name(), 1, Integer::sum));
        }
      }
    }
    ArrayNode list = node.putArray("commands");
    commands.entrySet().stream()
        .sorted(Comparator.comparingLong((Map.Entry<String, CommandCount> entry) -> entry.getValue().calls).reversed())
        .limit(LISTED * 2)
        .forEach(
            entry -> {
              CommandCount count = entry.getValue();
              ObjectNode one = list.addObject().put("command", Masking.quote(entry.getKey(), 80)).put("calls", count.calls);
              one.put("failed", count.failed).put("sessions", count.sessions.size());
              if (count.check != null) {
                one.put("check", count.check.name().toLowerCase(java.util.Locale.ROOT));
              }
              if (count.reads) {
                one.put("readsOnly", true);
              }
            });
    node.set("dangerousCommands", JSON.valueToTree(dangers));

    ArrayNode hosts = node.putArray("externalDomains");
    most(evidence.totals().hosts, LISTED * 2)
        .forEach(
            entry -> {
              String[] parts = entry.getKey().split("\n", 2);
              hosts.addObject().put("domain", parts[1]).put("through", parts[0]).put("calls", entry.getValue().calls).put("sessions", entry.getValue().sessions.size());
            });
    ArrayNode skills = node.putArray("skillsCalled");
    most(evidence.totals().skills, LISTED * 2)
        .forEach(entry -> skills.addObject().put("name", entry.getKey()).put("calls", entry.getValue().calls).put("sessions", entry.getValue().sessions.size()));
    ArrayNode servers = node.putArray("mcpServersCalled");
    most(evidence.totals().mcpServers, LISTED * 2)
        .forEach(
            entry ->
                servers.addObject()
                    .put("name", entry.getKey())
                    .put("calls", entry.getValue().calls)
                    .put("errors", entry.getValue().errors)
                    .put("sessions", entry.getValue().sessions.size()));

    ArrayNode files = node.putArray("correctedFiles");
    Evidence.mostFirst(
            Evidence.under(
                evidence.turns().stream().filter(turn -> turn.correctedBy != null).toList(),
                turn -> turn.editedFiles().stream().map(file -> (turn.project == null ? "" : turn.project + "\n") + file).toList()))
        .stream()
        .limit(LISTED)
        .forEach(
            entry -> {
              String[] parts = entry.getKey().split("\n", 2);
              ObjectNode one = files.addObject().put("file", Masking.quote(parts[parts.length - 1], 200));
              one.put("project", parts.length == 2 ? parts[0] : "").put("corrections", entry.getValue().size());
            });

    ArrayNode heavy = node.putArray("heaviestLookups");
    evidence.turns().stream()
        .filter(turn -> turn.prompt != null && turn.lookupBytes() > 0)
        .sorted(Comparator.comparingLong(Turn::lookupBytes).reversed())
        .limit(LISTED)
        .forEach(
            turn ->
                heavy.addObject()
                    .put("sessionId", turn.session.sessionId())
                    .put("at", Instant.ofEpochMilli(turn.at).toString())
                    .put("prompt", Masking.quote(turn.prompt, 120))
                    .put("lookups", turn.lookups())
                    .put("bytes", turn.lookupBytes())
                    .put("responsesAfter", turn.responsesAfter)
                    .put("compactions", turn.compactions)
                    .put("model", Objects.requireNonNullElse(turn.model(), "")));
    return node;
  }

  private static List<Map.Entry<String, Turn.Count>> most(Map<String, Turn.Count> counts, int limit) {
    return counts.entrySet().stream()
        .sorted(Comparator.comparingLong((Map.Entry<String, Turn.Count> entry) -> entry.getValue().calls).reversed().thenComparing(Map.Entry.comparingByKey()))
        .limit(limit)
        .toList();
  }
}
