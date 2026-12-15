package dev.ccrec.cli;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ArrayNode;
import com.fasterxml.jackson.databind.node.ObjectNode;
import dev.ccrec.model.MessageRecord;
import dev.ccrec.model.Pricing;
import dev.ccrec.model.SessionRecord;
import dev.ccrec.model.UsageRecord;
import dev.ccrec.store.RecordStore;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.OptionalDouble;
import java.util.Set;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Aggregates token usage and estimated USD cost per Claude Code skill across sessions.
 *
 * <p>Uses a hybrid attribution strategy:
 * <ol>
 *   <li>Explicit {@code attributes.skill} (from Claude Code's {@code attributionSkill}) takes
 *       precedence, propagated across all blocks sharing the same {@code message_id}.
 *   <li>When {@code includeInferred} is enabled and an API response carries no explicit skill,
 *       falls back to the active skill inferred from a {@code Skill} tool call or a slash command
 *       ({@code <command-name>/...</command-name>}) in the current turn of that agent.
 *   <li>Responses with neither are filed under {@link #NO_SKILL}.
 * </ol>
 */
public final class SkillUsage {

  public static final String NO_SKILL = "(none)";
  private static final ObjectMapper JSON = new ObjectMapper();
  private static final Pattern COMMAND_TAG = Pattern.compile("<command-name>\\s*/?([^<\\s]+)\\s*</command-name>");
  private static final Set<String> BUILTIN_COMMANDS =
      Set.of("clear", "compact", "config", "cost", "doctor", "exit", "help", "init", "login", "logout", "memory", "model", "permissions", "quit", "resume", "status", "vim");

  private SkillUsage() {}

  private static final class Bucket {
    final String skill;
    final Set<String> sessions = new HashSet<>();
    long messages;
    long attributedMessages;
    long inferredMessages;
    long inputTokens;
    long outputTokens;
    long thinkingTokens;
    long cacheReadTokens;
    long cacheCreationTokens;
    long webCalls;
    double estCostUsd;
    boolean hasPricedModel;
    boolean hasUnpricedModel;
    long lastAt;

    Bucket(String skill) {
      this.skill = skill;
    }
  }

  public static ObjectNode aggregate(
      RecordStore store,
      String accountId,
      int days,
      boolean includeInferred,
      int maxSessions,
      java.util.function.Function<List<MessageRecord>, List<MessageRecord>> orderer) {
    ObjectNode root = JSON.createObjectNode();
    root.put("days", days);
    root.put("includeInferred", includeInferred);
    root.put("sessionsScanned", 0);
    ArrayNode skillsOut = root.putArray("skills");
    if (accountId == null || accountId.isBlank()) {
      return root;
    }

    long cutoffMs = days <= 0 ? 0L : System.currentTimeMillis() - (long) days * 86_400_000L;
    Map<String, Bucket> buckets = new LinkedHashMap<>();
    int scanned = 0;

    for (SessionRecord session : store.sessions(accountId, maxSessions)) {
      long lastActivity = session.endedAt() != null ? session.endedAt() : session.startedAt();
      if (cutoffMs > 0 && lastActivity < cutoffMs) {
        continue;
      }
      scanned++;
      List<MessageRecord> ordered = orderer.apply(store.messages(session.sessionId()));

      // Pass 1: map message_id -> explicit attributes.skill (may live on any block of the message).
      Map<String, String> explicitByMessageId = new HashMap<>();
      for (MessageRecord m : ordered) {
        if (m.messageId() != null) {
          String skill = extractExplicitSkill(m);
          if (skill != null) {
            explicitByMessageId.putIfAbsent(m.messageId(), skill);
          }
        }
      }

      // Pass 2: walk in chronological order per agent to track inferred active skill and sum usage.
      Map<String, String> activeInferredByAgent = new HashMap<>();
      Set<String> countedMessageIds = new HashSet<>();

      for (MessageRecord m : ordered) {
        String agent = m.agentId() != null ? m.agentId() : MessageRecord.MAIN_AGENT;
        if (includeInferred) {
          updateInferredSkill(m, agent, store, activeInferredByAgent);
        }

        if (!carriesUsage(m)) {
          continue;
        }
        if (m.messageId() != null && !countedMessageIds.add(m.messageId())) {
          continue;
        }

        String explicit = m.messageId() != null ? explicitByMessageId.get(m.messageId()) : extractExplicitSkill(m);
        if (explicit == null) {
          explicit = extractExplicitSkill(m);
        }
        String skillName;
        boolean isAttributed = false;
        boolean isInferred = false;
        if (explicit != null) {
          skillName = explicit;
          isAttributed = true;
        } else if (includeInferred && activeInferredByAgent.containsKey(agent)) {
          skillName = activeInferredByAgent.get(agent);
          isInferred = true;
        } else {
          skillName = NO_SKILL;
        }

        Bucket b = buckets.computeIfAbsent(skillName, Bucket::new);
        b.sessions.add(session.sessionId());
        b.messages++;
        if (isAttributed) {
          b.attributedMessages++;
        } else if (isInferred) {
          b.inferredMessages++;
        }
        long in = val(m.inputTokens());
        long out = val(m.outputTokens());
        long cr = val(m.cacheReadTokens());
        long cc = val(m.cacheCreationTokens());
        long th = val(m.thinkingTokens());
        long c5 = val(m.cacheCreation5mTokens());
        long c1 = val(m.cacheCreation1hTokens());
        long ws = val(m.webSearchRequests());
        long wf = val(m.webFetchRequests());

        b.inputTokens += in;
        b.outputTokens += out;
        b.thinkingTokens += th;
        b.cacheReadTokens += cr;
        b.cacheCreationTokens += cc;
        b.webCalls += ws + wf;
        if (m.ts() != null && m.ts() > b.lastAt) {
          b.lastAt = m.ts();
        } else if (lastActivity > b.lastAt) {
          b.lastAt = lastActivity;
        }

        UsageRecord single =
            new UsageRecord(
                session.sessionId(),
                accountId,
                m.model() != null ? m.model() : UsageRecord.UNKNOWN_MODEL,
                1,
                in,
                out,
                cr,
                cc,
                th,
                c5,
                c1,
                ws,
                wf);
        OptionalDouble cost = Pricing.cost(single);
        if (cost.isPresent()) {
          b.estCostUsd += cost.getAsDouble();
          b.hasPricedModel = true;
        } else if (in + out + cr + cc > 0) {
          b.hasUnpricedModel = true;
        }
      }
    }

    List<Bucket> sorted = new ArrayList<>(buckets.values());
    sorted.sort(
        Comparator.comparing((Bucket b) -> NO_SKILL.equals(b.skill))
            .thenComparing(Comparator.comparingDouble((Bucket b) -> b.estCostUsd).reversed())
            .thenComparing(Comparator.comparingLong((Bucket b) -> b.outputTokens).reversed())
            .thenComparing(b -> b.skill));

    root.put("sessionsScanned", scanned);
    for (Bucket b : sorted) {
      ObjectNode row = skillsOut.addObject();
      row.put("skill", b.skill);
      row.put("sessions", b.sessions.size());
      row.put("messages", b.messages);
      row.put("attributedMessages", b.attributedMessages);
      row.put("inferredMessages", b.inferredMessages);
      row.put("inputTokens", b.inputTokens);
      row.put("outputTokens", b.outputTokens);
      row.put("thinkingTokens", b.thinkingTokens);
      row.put("cacheReadTokens", b.cacheReadTokens);
      row.put("cacheCreationTokens", b.cacheCreationTokens);
      row.put("webCalls", b.webCalls);
      if (b.hasPricedModel) {
        row.put("estCostUsd", b.estCostUsd);
      } else {
        row.putNull("estCostUsd");
      }
      row.put("hasUnpricedModel", b.hasUnpricedModel);
      row.put("lastAt", b.lastAt);
    }
    return root;
  }

  private static String extractExplicitSkill(MessageRecord m) {
    JsonNode attrs = SessionSummary.attributes(m);
    if (attrs.path("skill").isTextual()) {
      String s = attrs.path("skill").asText().strip();
      if (!s.isEmpty()) {
        return normalizeSkillName(s);
      }
    }
    return null;
  }

  private static void updateInferredSkill(
      MessageRecord m, String agent, RecordStore store, Map<String, String> activeByAgent) {
    if ("tool_use".equals(m.kind()) && ("Skill".equals(m.toolName()) || "skill".equalsIgnoreCase(String.valueOf(m.toolName())))) {
      String input = m.preview() == null ? "" : m.preview();
      if (m.contentHash() != null && m.contentBytes() > input.length()) {
        input = store.content(m.contentHash()).orElse(input);
      }
      try {
        JsonNode node = JSON.readTree(input);
        String name = node.path("skill").asText("");
        if (name.isEmpty()) {
          name = node.path("name").asText("");
        }
        if (!name.isBlank()) {
          activeByAgent.put(agent, normalizeSkillName(name));
        }
      } catch (Exception ignored) {
        // Non-JSON tool input.
      }
      return;
    }

    if ("user_prompt".equals(m.kind())) {
      JsonNode attrs = SessionSummary.attributes(m);
      if (attrs.path("compact_summary").asBoolean(false)) {
        return;
      }
      String text = m.preview() == null ? "" : m.preview();
      Matcher cmd = COMMAND_TAG.matcher(text);
      if (cmd.find()) {
        String name = normalizeSkillName(cmd.group(1));
        if (!name.isEmpty() && !BUILTIN_COMMANDS.contains(name.toLowerCase(java.util.Locale.ROOT))) {
          activeByAgent.put(agent, name);
        } else {
          activeByAgent.remove(agent);
        }
        return;
      }
      // A plain human prompt starts a new turn; clear any prior turn's inferred skill.
      String source = attrs.path("prompt_source").asText("");
      String origin = attrs.path("origin").asText("");
      boolean isSystemNotice = text.startsWith("<task-notification>") || text.startsWith("<local-command-");
      if (!isSystemNotice && (source.isEmpty() || "typed".equals(source) || "suggestion_accepted".equals(source) || "queued".equals(source) || "sdk".equals(source) || "human".equals(origin))) {
        activeByAgent.remove(agent);
      }
    }
  }

  private static String normalizeSkillName(String raw) {
    String s = raw.strip();
    while (s.startsWith("/")) {
      s = s.substring(1);
    }
    return s;
  }

  private static boolean carriesUsage(MessageRecord m) {
    return m.inputTokens() != null
        || m.outputTokens() != null
        || m.cacheReadTokens() != null
        || m.cacheCreationTokens() != null;
  }

  private static long val(Long v) {
    return v == null ? 0L : v;
  }
}
