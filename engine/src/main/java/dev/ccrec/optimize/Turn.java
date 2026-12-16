package dev.ccrec.optimize;

import com.fasterxml.jackson.core.JsonProcessingException;
import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import dev.ccrec.cli.ActiveSessions;
import dev.ccrec.cli.PromptCoachAnalyzer;
import dev.ccrec.cli.SessionSummary;
import dev.ccrec.cli.SkillUsage;
import dev.ccrec.model.MessageRecord;
import dev.ccrec.model.Pricing;
import dev.ccrec.model.SessionRecord;
import dev.ccrec.model.UsageRecord;
import dev.ccrec.net.NetworkUse;
import java.nio.file.InvalidPathException;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.function.Function;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** What a person asked for once, and everything Claude did until they spoke again. */
final class Turn {

  /** Only the beginning of a command is kept: enough to tell it by, and many are long scripts. */
  private static final int COMMAND_CHARS = 2000;
  private static final long MOST_RESULT = 100_000;

  /** A call of the main thread. */
  static final class Step {
    final String tool;
    /** The whole command line of a {@code Bash} call, else null. */
    final String command;
    final List<ShellCommand> commands;
    /** The file a file tool was given, else null. */
    final String file;
    boolean failed;
    /** Refused by the person. */
    boolean denied;
    long resultBytes;
    /** Where a {@code WebFetch} went. */
    Set<String> hosts = Set.of();

    Step(String tool, String command, String file) {
      this.tool = tool;
      this.command = command;
      this.commands = command == null ? List.of() : ShellCommand.of(command);
      this.file = file;
    }

    /** What it did, without what it did it to; null when there is nothing to tell it by. */
    String key() {
      if (command == null) {
        return tool;
      }
      return commands.isEmpty() ? null : "Bash(" + commands.get(0).key() + ")";
    }

    boolean edits() {
      return EDITS.contains(tool);
    }

    boolean looksUp() {
      return LOOKUPS.contains(tool) || !commands.isEmpty() && LOOKING.matcher(commands.get(0).key()).matches();
    }
  }

  private static final ObjectMapper JSON = new ObjectMapper();
  private static final Set<String> EDITS = Set.of("Edit", "Write", "MultiEdit", "NotebookEdit");
  private static final Set<String> LOOKUPS = Set.of("Read", "Grep", "Glob", "LS", "WebFetch", "WebSearch");
  private static final Pattern LOOKING = Pattern.compile("cat|head|tail|grep|rg|find|ls|sed|awk|wc|jq|git (log|show|diff|blame)");
  /** What sets the turn before right, beyond an outright "no". */
  private static final Pattern REWORK =
      Pattern.compile(
          "(?i)(直って|修正されて|反映されて|なって|されて|できて|動いて|消えて)い?(ない|ません)|やり直し|元に戻して|(ではなく|じゃなく)て?.{1,40}(して|に変え|に直)"
              + "|間違って(い|る|ます)|\\b(revert|undo) (that|this|it|the)\\b|\\bstill (not|fails?|failing|broken|wrong|doesn't)\\b|\\b(is|are|was) (not right|not correct|incorrect)\\b");
  private static final int REWORK_CHARS = 300;

  /** The refusals that were a person's; the others are of rules and of Claude Code itself. */
  private static final Set<String> BY_PERSON = Set.of("user-rejected", "interrupted");

  private static final Pattern FILE = Pattern.compile("\"(?:file_path|notebook_path|path)\"\\s*:\\s*(\"(?:\\\\.|[^\"\\\\])*\")");

  final SessionRecord session;
  /** The top of the repository it ran in, or the folder itself; null when the session has none. */
  final Path project;
  /** Null for what happened before the first prompt of the period. */
  final String prompt;
  final long at;
  /** False for a prompt a program wrote, through the SDK or {@code claude -p}. */
  final boolean byPerson;
  /** Whether the prompt sets right what the turn before it did. */
  final boolean corrects;
  /** The turn that set this one right, or null. */
  Turn correctedBy;
  /** The turn this one set right, or null. */
  Turn corrected;
  boolean interrupted;
  /** The skills and commands called, whoever called them. */
  final Set<String> skills = new LinkedHashSet<>();
  final List<Step> steps = new ArrayList<>();
  long tokens;
  long cacheReadTokens;
  double costUsd;
  long responses;
  int compactions;
  /** How many more responses the main thread gave after this turn, each reading again what it left in the context. */
  long responsesAfter;
  final Map<String, Long> models = new HashMap<>();

  private Turn(SessionRecord session, Path project, String prompt, long at, boolean byPerson) {
    this.session = session;
    this.project = project;
    this.prompt = prompt;
    this.at = at;
    this.byPerson = byPerson;
    this.corrects =
        byPerson
            && (PromptCoachAnalyzer.isCorrection(prompt) || REWORK.matcher(prompt.substring(0, Math.min(REWORK_CHARS, prompt.length()))).find());
  }

  boolean usedSkill() {
    return !skills.isEmpty();
  }

  /** Whether the person stopped it, refused a call of it or set it right. */
  boolean objectedTo() {
    return interrupted || correctedBy != null || steps.stream().anyMatch(step -> step.denied);
  }

  String model() {
    return models.entrySet().stream().max(Map.Entry.comparingByValue()).map(Map.Entry::getKey).orElse(null);
  }

  boolean edited() {
    return steps.stream().anyMatch(Step::edits);
  }

  Set<String> editedFiles() {
    Set<String> files = new LinkedHashSet<>();
    steps.stream().filter(step -> step.edits() && step.file != null).forEach(step -> files.add(relative(step.file)));
    return files;
  }

  long lookupBytes() {
    return steps.stream().filter(Step::looksUp).mapToLong(step -> step.resultBytes).sum();
  }

  long lookups() {
    return steps.stream().filter(Step::looksUp).count();
  }

  /** A file as the project names it; whole when it is elsewhere. */
  String relative(String file) {
    try {
      Path path = Path.of(file).normalize();
      return project != null && path.startsWith(project) ? project.relativize(path).toString() : path.toString();
    } catch (InvalidPathException e) {
      return file;
    }
  }

  // ---- what is added up over all sessions -----------------------------------------------------

  /** Uses of one thing: of a skill, of an MCP server, of a host. */
  static final class Count {
    long calls;
    long errors;
    final Set<String> sessions = new LinkedHashSet<>();
  }

  static final class Totals {
    final Map<String, Count> skills = new HashMap<>();
    final Map<String, Count> mcpServers = new HashMap<>();
    /** By {@code web} or {@code shell}, a line break, and the host. */
    final Map<String, Count> hosts = new HashMap<>();
  }

  private static void count(Map<String, Count> counts, String name, String sessionId) {
    Count count = counts.computeIfAbsent(name, n -> new Count());
    count.calls++;
    count.sessions.add(sessionId);
  }

  /**
   * Reads one session.
   *
   * @param ordered its records in the order they happened
   * @param since what happened before this is passed over, and what happened after {@code until}
   */
  static List<Turn> of(
      SessionRecord session,
      Path project,
      List<MessageRecord> ordered,
      long since,
      long until,
      Function<String, Optional<String>> contents,
      Totals totals) {
    List<Turn> turns = new ArrayList<>();
    Turn turn = new Turn(session, project, null, session.startedAt(), false);
    turns.add(turn);
    Map<String, Step> steps = new HashMap<>();
    Map<String, String> servers = new HashMap<>();
    Set<String> calls = new HashSet<>();
    Set<String> messages = new HashSet<>();
    for (MessageRecord m : ordered) {
      long at = m.ts() != null ? m.ts() : ActiveSessions.lastActivity(session);
      if (at < since || at > until) {
        continue;
      }
      boolean main = MessageRecord.MAIN_AGENT.equals(m.agentId());
      JsonNode said = SessionSummary.attributes(m);
      if (main && "user_prompt".equals(m.kind())) {
        String command = SkillUsage.typedCommand(m);
        // What a command typed with ! printed is recorded as a prompt too.
        boolean printed = m.preview() != null && m.preview().startsWith("<bash-");
        if (!printed && PromptCoachAnalyzer.isHumanPrompt(m) || command != null && !said.path("compact_summary").asBoolean(false)) {
          Turn before = turn;
          boolean byPerson =
              !"sdk".equals(said.path("prompt_source").asText())
                  && (session.entrypoint() == null || !session.entrypoint().startsWith("sdk"));
          turn = new Turn(session, project, command != null ? "/" + command : m.preview().strip(), at, byPerson);
          turns.add(turn);
          if (command != null) {
            turn.skills.add(command);
          }
          if (turn.corrects) {
            before.correctedBy = turn;
            turn.corrected = before;
          }
          if (command != null && !command.isEmpty()) {
            count(totals.skills, command, session.sessionId());
          }
        }
      }
      turn.interrupted |= main && said.path("interrupted").asBoolean(false);

      if ("tool_use".equals(m.kind()) && (m.toolUseId() == null || calls.add(m.toolUseId()))) {
        turn.call(m, main, contents, totals, steps, servers);
      } else if ("tool_result".equals(m.kind()) && m.toolUseId() != null) {
        boolean failed = "error".equals(m.subtype());
        Step step = steps.get(m.toolUseId());
        if (step != null) {
          step.failed = failed;
          step.denied = BY_PERSON.contains(said.path("tool_denial").asText());
          // A picture is far longer as text than it is in tokens; no text result is longer than this.
          step.resultBytes = Math.min(MOST_RESULT, m.contentBytes());
        }
        String server = servers.remove(m.toolUseId());
        if (server != null && failed) {
          totals.mcpServers.get(server).errors++;
        }
      } else if (main && "system".equals(m.kind()) && "compact_boundary".equals(m.subtype())) {
        turn.compactions++;
      }

      if (m.outputTokens() != null && (m.messageId() == null || messages.add(m.messageId()))) {
        turn.spent(m, main);
      }
    }
    long after = 0;
    for (int i = turns.size() - 1; i >= 0; i--) {
      turns.get(i).responsesAfter = after;
      after += turns.get(i).responses;
      if (turns.get(i).compactions > 0) {
        after = 0; // what was read before a compaction is no longer carried along
      }
    }
    return turns;
  }

  private void call(
      MessageRecord m,
      boolean main,
      Function<String, Optional<String>> contents,
      Totals totals,
      Map<String, Step> byId,
      Map<String, String> servers) {
    String tool = m.toolName() == null ? "" : m.toolName();
    String skill = SkillUsage.calledSkill(m, contents);
    if (skill != null) {
      skills.add(skill);
      if (!skill.isEmpty()) {
        count(totals.skills, skill, session.sessionId());
      }
    }
    if (tool.startsWith("mcp__")) {
      String[] parts = tool.split("__", 3);
      String server = parts.length == 3 ? parts[1] : tool;
      count(totals.mcpServers, server, session.sessionId());
      if (m.toolUseId() != null) {
        servers.put(m.toolUseId(), server);
      }
    }
    String command = null;
    Set<String> hosts = new LinkedHashSet<>();
    if ("Bash".equals(tool) || "WebFetch".equals(tool)) {
      String input = SkillUsage.fullText(m, contents);
      NetworkUse.of(tool, input, Set.of())
          .ifPresent(
              use -> {
                hosts.addAll(use.hosts());
                use.hosts().forEach(host -> count(totals.hosts, use.category() + "\n" + host, session.sessionId()));
              });
      if ("Bash".equals(tool)) {
        try {
          command = JSON.readTree(input).path("command").asText("");
        } catch (JsonProcessingException e) {
          command = "";
        }
        command = command.substring(0, Math.min(COMMAND_CHARS, command.length()));
      }
    }
    if (main) {
      Step step = new Step(tool, command, command == null ? file(m.preview()) : null);
      step.hosts = hosts;
      steps.add(step);
      if (m.toolUseId() != null) {
        byId.put(m.toolUseId(), step);
      }
    }
  }

  /** The path comes first in a file tool's input, so the beginning of the text has it whole. */
  private static String file(String input) {
    Matcher file = FILE.matcher(input == null ? "" : input);
    if (file.find()) {
      try {
        return JSON.readTree(file.group(1)).asText();
      } catch (JsonProcessingException e) {
        return null;
      }
    }
    return null;
  }

  private void spent(MessageRecord m, boolean main) {
    long in = value(m.inputTokens());
    long out = value(m.outputTokens());
    long read = value(m.cacheReadTokens());
    long written = value(m.cacheCreationTokens());
    tokens += in + out + written;
    cacheReadTokens += read;
    String model = m.model() != null ? m.model() : UsageRecord.UNKNOWN_MODEL;
    if (main) {
      responses++;
      models.merge(model, 1L, Long::sum);
    }
    costUsd +=
        Pricing.cost(
                new UsageRecord(
                    session.sessionId(), m.accountId(), model, 1, in, out, read, written, value(m.thinkingTokens()),
                    value(m.cacheCreation5mTokens()), value(m.cacheCreation1hTokens()), value(m.webSearchRequests()),
                    value(m.webFetchRequests())))
            .orElse(0);
  }

  private static long value(Long value) {
    return value == null ? 0 : value;
  }
}
