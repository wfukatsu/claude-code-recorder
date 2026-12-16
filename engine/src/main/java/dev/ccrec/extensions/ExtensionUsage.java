package dev.ccrec.extensions;

import com.fasterxml.jackson.core.JsonProcessingException;
import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import dev.ccrec.cli.ActiveSessions;
import dev.ccrec.cli.SessionSummary;
import dev.ccrec.cli.SkillUsage;
import dev.ccrec.model.MessageRecord;
import dev.ccrec.model.SessionRecord;
import dev.ccrec.store.RecordStore;
import java.util.ArrayList;
import java.util.Collections;
import java.util.EnumSet;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.function.Function;
import java.util.regex.Pattern;

/**
 * How often the recordings show each extension in use, by the name it was called or the path it was
 * loaded from. It does not know what is installed.
 *
 * <p>Of a session that began before the period, only what happened in the period counts.
 *
 * @param spent what each skill cost, as the skill usage of the same period gives it
 * @param signals the kinds of record the period has at all: without one, no use proves nothing
 * @param sessions the sessions looked at
 * @param capped whether the period has more sessions than were looked at
 */
public record ExtensionUsage(
    List<Use> uses, Map<String, JsonNode> spent, Set<Signal> signals, List<SessionRecord> sessions, boolean capped) {

  public enum How {
    /** A call of the {@code Skill} tool. */
    SKILL,
    /** {@code /name} typed by the person: a skill or a command. */
    TYPED,
    /** Responses Claude Code put down to a skill. They do not tell how often it was called. */
    ATTRIBUTED,
    AGENT,
    RULE,
    INSTRUCTIONS
  }

  public enum Signal {
    TOOL_USE,
    USER_PROMPT,
    INSTRUCTIONS,
    /** A rule among the files loaded at the start of a session. */
    RULE_AT_START,
    NESTED_MEMORY
  }

  /**
   * @param name what was called; null for a rule and for instructions
   * @param path the file that was loaded, or the folder of the skill, see {@link #withoutVersion};
   *     null when the recording does not tell it
   * @param sessions how often in each session, by its id
   */
  public record Use(How how, String name, String path, long count, long lastAt, Map<String, Integer> sessions) {}

  private static final ObjectMapper JSON = new ObjectMapper();
  private static final String BASE = "Base directory for this skill:";
  private static final String DEFAULT_AGENT = "general-purpose";
  private static final Pattern PLUGIN_VERSION = Pattern.compile("(/plugins/cache/[^/]+/[^/]+)/[^/]+(?=/|$)");

  /** A path in the cache of plugins without the folder of the version, so that all versions are one. */
  static String withoutVersion(String path) {
    return PLUGIN_VERSION.matcher(path).replaceFirst("$1");
  }

  /** @param orderer puts a session's records in order, keeping each agent's as written */
  public static ExtensionUsage of(
      RecordStore store,
      String accountId,
      int days,
      int maxSessions,
      Function<List<MessageRecord>, List<MessageRecord>> orderer) {
    if (accountId == null || accountId.isBlank()) {
      return new ExtensionUsage(List.of(), Map.of(), Set.of(), List.of(), false);
    }
    ActiveSessions active = ActiveSessions.of(store, accountId, days, maxSessions);
    Counter counter = new Counter(store, active.since());
    SkillUsage.Tally tally = new SkillUsage.Tally(accountId, true, active.since(), store::content);
    for (SessionRecord session : active.sessions()) {
      List<MessageRecord> ordered = orderer.apply(store.usageMessages(session.sessionId()));
      tally.add(session, ordered);
      counter.add(session, ordered);
    }
    Map<String, JsonNode> spent = new LinkedHashMap<>();
    tally.rows().forEach(row -> spent.put(row.path("skill").asText(), row));
    spent.remove(SkillUsage.NO_SKILL);
    return new ExtensionUsage(counter.uses(), spent, counter.signals, active.sessions(), active.capped());
  }

  private static final class Counter {

    private record Key(How how, String name, String path) {}

    private static final class Sum {
      long count;
      long lastAt;
      final Map<String, Integer> sessions = new LinkedHashMap<>();
    }

    /** A call whose skill's folder may still follow. */
    private record Called(How how, String name, long at) {}

    private record Loaded(String path, boolean rule) {}

    private final RecordStore store;
    private final long since;
    private final Map<Key, Sum> sums = new LinkedHashMap<>();
    private final Set<Signal> signals = EnumSet.noneOf(Signal.class);
    /** The same instructions start one session after another: each text is read and parsed once. */
    private final Map<String, List<Loaded>> loadedByHash = new HashMap<>();

    /** @param since what happened before this is followed, since a later use can depend on it, but not counted */
    Counter(RecordStore store, long since) {
      this.store = store;
      this.since = since;
    }

    List<Use> uses() {
      List<Use> uses = new ArrayList<>();
      sums.forEach(
          (key, sum) ->
              uses.add(
                  new Use(
                      key.how(), key.name(), key.path(), sum.count, sum.lastAt, Collections.unmodifiableMap(sum.sessions))));
      return uses;
    }

    void add(SessionRecord session, List<MessageRecord> ordered) {
      Map<String, List<Called>> waiting = new HashMap<>();
      // A subagent's records can begin with a copy of the conversation it was started from.
      Set<String> calls = new HashSet<>();
      for (MessageRecord m : ordered) {
        long at = m.ts() != null ? m.ts() : ActiveSessions.lastActivity(session);
        String attributed = SkillUsage.extractExplicitSkill(m);
        if (attributed != null) {
          count(new Key(How.ATTRIBUTED, attributed, null), 0, at, session);
        }
        switch (m.kind()) {
          case "tool_use" -> {
            signal(Signal.TOOL_USE, at);
            if (m.toolUseId() != null && !calls.add(m.toolUseId())) {
              continue;
            }
            String skill = SkillUsage.calledSkill(m, store::content);
            if (skill != null && !skill.isEmpty()) {
              waiting.computeIfAbsent(m.agentId(), k -> new ArrayList<>()).add(new Called(How.SKILL, skill, at));
            } else if ("Agent".equals(m.toolName()) || "Task".equals(m.toolName())) {
              String type = agentType(m);
              if (type != null) {
                count(new Key(How.AGENT, type, null), 1, at, session);
              }
            }
          }
          case "user_prompt" -> {
            signal(Signal.USER_PROMPT, at);
            String command = SkillUsage.typedCommand(m);
            if (command != null && !command.isEmpty() && !SessionSummary.attributes(m).path("compact_summary").asBoolean(false)) {
              // Nothing said before a person's next command follows after it.
              settle(waiting.remove(m.agentId()), session);
              waiting.computeIfAbsent(m.agentId(), k -> new ArrayList<>()).add(new Called(How.TYPED, command, at));
            }
          }
          case "user_meta" -> {
            if (m.preview() != null && m.preview().startsWith(BASE)) {
              String folder = m.preview().substring(BASE.length()).lines().findFirst().orElse("").strip();
              Called called = take(waiting.getOrDefault(m.agentId(), List.of()), folder);
              if (called != null) {
                count(new Key(called.how(), called.name(), withoutVersion(folder)), 1, called.at(), session);
              }
            }
          }
          case "context" -> {
            if ("instructions".equals(m.subtype())) {
              signal(Signal.INSTRUCTIONS, at);
            } else if ("nested_memory".equals(m.subtype())) {
              signal(Signal.NESTED_MEMORY, at);
            } else {
              continue;
            }
            for (Loaded loaded : loaded(m)) {
              if (loaded.rule() && "instructions".equals(m.subtype())) {
                signal(Signal.RULE_AT_START, at);
              }
              count(new Key(loaded.rule() ? How.RULE : How.INSTRUCTIONS, null, loaded.path()), 1, at, session);
            }
          }
          default -> {}
        }
      }
      waiting.values().forEach(left -> settle(left, session));
    }

    /** Calls no folder followed: counted, but by name only. */
    private void settle(List<Called> left, SessionRecord session) {
      if (left != null) {
        left.forEach(called -> count(new Key(called.how(), called.name(), null), 1, called.at(), session));
      }
    }

    /**
     * The call a folder belongs to. Several calls can be made at once, and one can fail and have no
     * folder: the latest of the folder's name is taken, or the only one there is, since a skill's
     * name need not be its folder's.
     */
    private static Called take(List<Called> waiting, String folder) {
      String folderName = folder.replaceFirst("/+$", "").replaceFirst("^.*/", "");
      for (int i = waiting.size() - 1; i >= 0; i--) {
        if (waiting.get(i).name().replaceFirst("^.*:", "").equals(folderName)) {
          return waiting.remove(i);
        }
      }
      return waiting.size() == 1 ? waiting.remove(0) : null;
    }

    private void signal(Signal signal, long at) {
      if (at >= since) {
        signals.add(signal);
      }
    }

    private void count(Key key, int times, long at, SessionRecord session) {
      if (at < since) {
        return;
      }
      Sum sum = sums.computeIfAbsent(key, k -> new Sum());
      sum.count += times;
      sum.lastAt = Math.max(sum.lastAt, at);
      sum.sessions.merge(session.sessionId(), times, Integer::sum);
    }

    private String agentType(MessageRecord m) {
      try {
        return JSON.readTree(SkillUsage.fullText(m, store::content)).path("subagent_type").asText(DEFAULT_AGENT);
      } catch (JsonProcessingException e) {
        return null;
      }
    }

    private List<Loaded> loaded(MessageRecord m) {
      return m.contentHash() == null ? read(m) : loadedByHash.computeIfAbsent(m.contentHash(), hash -> read(m));
    }

    private List<Loaded> read(MessageRecord m) {
      JsonNode context;
      try {
        context = JSON.readTree(SkillUsage.fullText(m, store::content));
      } catch (JsonProcessingException e) {
        return List.of();
      }
      Set<Loaded> loaded = new LinkedHashSet<>();
      for (JsonNode file : context.has("files") ? context.path("files") : List.of(context)) {
        String path = file.path("path").asText("");
        if (!path.isEmpty() && !"AutoMem".equals(file.path("type").asText())) {
          boolean rule = path.contains("/.claude/rules/") || file.path("content").path("isRule").asBoolean(false);
          loaded.add(new Loaded(path, rule));
        }
      }
      return List.copyOf(loaded);
    }
  }
}
