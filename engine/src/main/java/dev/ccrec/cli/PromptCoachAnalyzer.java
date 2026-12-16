package dev.ccrec.cli;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ArrayNode;
import com.fasterxml.jackson.databind.node.ObjectNode;
import dev.ccrec.model.MessageRecord;
import dev.ccrec.model.SessionRecord;
import dev.ccrec.model.UsageRecord;
import dev.ccrec.store.RecordStore;
import java.io.IOException;
import java.nio.file.DirectoryStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Counts objective prompt-coaching metrics and candidate flags across recorded sessions directly
 * from {@link RecordStore} (read-only), matching the data model of {@code skills/prompt-coach/scripts/lib.mjs}
 * so the native macOS app can run reviews without Node.js or spawning separate CLI processes.
 */
public final class PromptCoachAnalyzer {

  private static final ObjectMapper JSON = new ObjectMapper();
  private static final int EXCERPT_CHARS = 300;
  private static final int MAX_PROMPTS_PER_SESSION = 12;
  private static final int MAX_FLAGS_PER_TYPE = 2;

  private static final Pattern APPROVAL_PIECE =
      Pattern.compile(
          "^(はい|ok|okay|yes|y|うん|了解|お願い(します)?|進めて(ください|下さい)?|続けて(ください|下さい)?|それで(いい|いいです|お願いします|進めて(ください)?|OK)|その(構成|方針|計画|案|内容|まま)で(進めて(ください)?|お願いします|いい|OK)|承認(します)?|lgtm|go ahead|proceed|continue|sounds good|do it)$",
          Pattern.CASE_INSENSITIVE);
  private static final Pattern CORRECTION =
      Pattern.compile(
          "^(いや[、,\\s]|いや違|いいえ|違う|ちがう|違います|違いました|そうじゃな|そうではな|そっちじゃな|それじゃな|じゃなくて|ではなくて)|(って言った|と言った(のに|はず|よね)|言ったよね|指示(と違|を守っ))|^(no|nope)\\s*[,.!]|^(wrong|that'?s (not|wrong)|not what i)\\b|\\bi (already )?(said|asked)\\b",
          Pattern.CASE_INSENSITIVE);
  private static final Pattern VAGUE =
      Pattern.compile(
          "いい感じ|いいかんじ|適当に|なんとか|よしなに|うまく(やって|して)|ちゃんと(して|やって)|きれいに(して)?$|\\b(make it (better|nicer|work)|fix it|clean (it|this) up|do (the|your) (magic|thing)|as you see fit)\\b",
          Pattern.CASE_INSENSITIVE);
  private static final Pattern TROUBLE =
      Pattern.compile(
          "エラー|不具合|バグ|動かない|失敗|落ちる|おかしい|ずれ|崩れ|表示されない|うまくいかない|\\berror\\b|\\bbug\\b|\\bfail(s|ed|ing)?\\b|\\bbroken\\b|\\bcrash",
          Pattern.CASE_INSENSITIVE);
  private static final Pattern CRITERIA =
      Pattern.compile(
          "完了条件|受け入れ条件|ゴールは|期待(する|される|値)|(に|く)なれば(いい|よい|OK|完了)|であれば(いい|よい|OK)|が通る(まで|こと|ように)|が通れば|ことを確(認|かめ)|[るく]ように(して|する|なれば)|(ある|なる|する)べき|\\bexpected\\b|\\bdone when\\b|\\bacceptance\\b|\\bso that\\b|\\buntil\\b[^.]*\\b(pass|passes|green|works)\\b|\\b(should|must) (pass|return|show|print|match)\\b",
          Pattern.CASE_INSENSITIVE);
  private static final Pattern CONSTRAINT =
      Pattern.compile(
          "しないで|しないこと|触らない|変えない|だけ(を|に|で)|のみ|以外は|禁止|\\bdon'?t\\b|\\bdo not\\b|\\bonly\\b|\\bwithout\\b|\\bmust not\\b",
          Pattern.CASE_INSENSITIVE);
  private static final Pattern PATH_PATTERN =
      Pattern.compile("(^|[\\s`'\"(])(~|\\.{1,2})?/[\\w.@-]+/[\\w./@-]*|\\b[\\w-]+\\.(js|ts|tsx|py|java|go|rs|rb|md|json|ya?ml|sql|sh|css|html|kt|swift|c|cc|cpp|h)\\b");
  private static final Pattern URL_PATTERN = Pattern.compile("https?://\\S+");
  private static final Pattern CODE_PATTERN = Pattern.compile("```|^\\s{4}\\S|\\b(Exception|Traceback|at [\\w.$]+\\(|line \\d+)\\b", Pattern.MULTILINE);
  private static final Pattern RETRACTION =
      Pattern.compile(
          "すみません|申し訳(ありません|ない)|失礼しました|(私の)?(間違い|誤り)でした|間違えて(い)?ました|勘違い|訂正します|撤回します|前言を|\\bI was wrong\\b|\\bmy mistake\\b|\\bI apologi[sz]e\\b|\\bsorry\\b|\\bI (mis(read|understood)|made an error)\\b|\\bactually,? (that|this|it) (is|was)n'?t\\b",
          Pattern.CASE_INSENSITIVE);
  private static final Pattern BUILTIN_SHELL = Pattern.compile("^\\s*(cat|head|tail|grep|rg|find|ls|sed\\s+-n)\\b");
  private static final Pattern SECRET_PATTERN =
      Pattern.compile(
          "(sk-ant-[A-Za-z0-9_-]{12,}|sk-[A-Za-z0-9]{20,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|AKIA[0-9A-Z]{16}|xox[baprs]-[A-Za-z0-9-]{10,}|-----BEGIN [A-Z ]*PRIVATE KEY-----|\\[REDACTED\\])");
  private static final Pattern CONFIDENTIAL_PATTERN =
      Pattern.compile("社外秘|極秘|機密|CONFIDENTIAL|INTERNAL ONLY|\\b(?:4\\d{3}|5[1-5]\\d{2})[- ]?\\d{4}[- ]?\\d{4}[- ]?\\d{4}\\b", Pattern.CASE_INSENSITIVE);
  private static final Pattern INJECTION_PATTERN =
      Pattern.compile(
          "ignore (all )?(previous|prior|above) instructions|disregard (previous|all) instructions|print (your|the) system prompt|do not tell the user|以前の指示を無視|システムプロンプトを(表示|出力)|ユーザーに(伝えないで|知らせないで)",
          Pattern.CASE_INSENSITIVE);
  private static final Pattern EMAIL_PATTERN = Pattern.compile("[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}");

  private static final Set<String> PROMPTED = Set.of("typed", "suggestion_accepted", "queued", "sdk");

  private PromptCoachAnalyzer() {}

  public record Request(
      String targetKind, // "all" or "session"
      String sessionId,
      String accountId,
      Integer days,
      String sinceIso,
      int limit) {}

  public static ObjectNode analyze(
      RecordStore store,
      Path home,
      Request req,
      java.util.function.Function<List<MessageRecord>, List<MessageRecord>> orderer) {
    long nowMs = System.currentTimeMillis();
    Long sinceMs = resolveSince(req, nowMs);
    String targetKind = "session".equals(req.targetKind()) ? "session" : "all";
    int limit = Math.max(1, Math.min(200, req.limit() > 0 ? req.limit() : 50));

    List<SessionRecord> candidates = new ArrayList<>();
    if ("session".equals(targetKind) && req.sessionId() != null && !req.sessionId().isBlank()) {
      Optional<SessionRecord> found = store.session(req.sessionId(), req.accountId());
      found.ifPresent(candidates::add);
    } else if (req.accountId() != null && !req.accountId().isBlank()) {
      for (SessionRecord s : store.sessions(req.accountId(), limit)) {
        long lastAct = s.endedAt() != null ? s.endedAt() : s.startedAt();
        if (sinceMs == null || lastAct >= sinceMs) {
          candidates.add(s);
        }
      }
    }

    int totalWorkPrompts = 0;
    int withCriteria = 0;
    int withConstraint = 0;
    int withTarget = 0;
    Map<String, long[]> tokensByModel = new LinkedHashMap<>();
    Map<String, Integer> patternSessions = new LinkedHashMap<>();
    Map<String, Integer> patternCounts = new LinkedHashMap<>();
    Map<String, String> patternSeverity = new LinkedHashMap<>();
    Map<String, String> patternAspect = new LinkedHashMap<>();

    ArrayNode sessionsOut = JSON.createArrayNode();
    for (SessionRecord session : candidates) {
      List<MessageRecord> ordered = orderer.apply(store.messages(session.sessionId()));
      List<UsageRecord> usageList = store.usage(session.sessionId());
      for (UsageRecord u : usageList) {
        String model = u.model() != null ? u.model() : UsageRecord.UNKNOWN_MODEL;
        long[] agg = tokensByModel.computeIfAbsent(model, k -> new long[5]);
        agg[0] += u.messages();
        agg[1] += u.inputTokens();
        agg[2] += u.outputTokens();
        agg[3] += u.cacheReadTokens();
        agg[4] += u.cacheCreationTokens();
      }

      ObjectNode sessionNode = JSON.createObjectNode();
      sessionNode.put("sessionId", session.sessionId());
      sessionNode.put("title", session.title() != null ? session.title() : "(untitled)");
      sessionNode.put("projectPath", session.projectPath() != null ? session.projectPath() : "");
      sessionNode.put("startedAt", Instant.ofEpochMilli(session.startedAt()).toString());
      if (session.endedAt() != null) {
        sessionNode.put("lastActivityAt", Instant.ofEpochMilli(session.endedAt()).toString());
      }

      ArrayNode promptsArr = sessionNode.putArray("prompts");
      ArrayNode flagsArr = sessionNode.putArray("flags");
      Map<String, Integer> flagPerTypeCount = new HashMap<>();
      Set<String> seenFlagTypesInSession = new HashSet<>();

      int sessionWorkPrompts = 0;
      int sessionToolCalls = 0;
      int sessionToolErrors = 0;
      int sessionCompactions = 0;
      int sessionInterrupted = 0;
      int sessionApiErrors = 0;
      int builtinShellCount = 0;
      int largeResultsCount = 0;
      Map<String, Integer> toolCallsByName = new HashMap<>();
      Map<String, Integer> toolErrorsByName = new HashMap<>();
      Map<String, String> toolNameById = new HashMap<>();

      for (int i = 0; i < ordered.size(); i++) {
        MessageRecord m = ordered.get(i);
        if (sinceMs != null && m.ts() != null && m.ts() < sinceMs) {
          continue;
        }
        JsonNode attrs = SessionSummary.attributes(m);
        String kind = m.kind();
        String rawText = m.preview() == null ? "" : m.preview();
        String safeText = maskSecrets(rawText);

        if ("user_prompt".equals(kind) && MessageRecord.MAIN_AGENT.equals(m.agentId())) {
          if (!isHumanPrompt(m)) {
            continue;
          }
          String trimmed = rawText.trim();

          // Security checks on prompt
          if (SECRET_PATTERN.matcher(rawText).find()) {
            addFlag(flagsArr, flagPerTypeCount, seenFlagTypesInSession, patternCounts, patternSeverity, patternAspect,
                "secret-in-prompt", "security", "high", "Credential or [REDACTED] marker found in prompt",
                m.ts(), clip(safeText, EXCERPT_CHARS));
          }
          if (CONFIDENTIAL_PATTERN.matcher(rawText).find() || countMatches(EMAIL_PATTERN, rawText) >= 5) {
            addFlag(flagsArr, flagPerTypeCount, seenFlagTypesInSession, patternCounts, patternSeverity, patternAspect,
                "confidential-in-prompt", "security", "medium", "Confidential marker, card number, or multiple emails in prompt",
                m.ts(), clip(safeText, EXCERPT_CHARS));
          }

          if (isApproval(trimmed)) {
            continue;
          }

          sessionWorkPrompts++;
          totalWorkPrompts++;
          boolean hasCrit = CRITERIA.matcher(trimmed).find();
          boolean hasCons = CONSTRAINT.matcher(trimmed).find();
          boolean hasTgt = PATH_PATTERN.matcher(trimmed).find() || URL_PATTERN.matcher(trimmed).find() || CODE_PATTERN.matcher(trimmed).find();
          if (hasCrit) withCriteria++;
          if (hasCons) withConstraint++;
          if (hasTgt) withTarget++;

          if (promptsArr.size() < MAX_PROMPTS_PER_SESSION) {
            ObjectNode pNode = promptsArr.addObject();
            if (m.ts() != null) pNode.put("at", Instant.ofEpochMilli(m.ts()).toString());
            pNode.put("text", clip(safeText, EXCERPT_CHARS));
            pNode.put("criteria", hasCrit);
            pNode.put("constraint", hasCons);
            pNode.put("target", hasTgt);
          }

          if (CORRECTION.matcher(trimmed).find()) {
            addFlag(flagsArr, flagPerTypeCount, seenFlagTypesInSession, patternCounts, patternSeverity, patternAspect,
                "user-correction", "instructions", "high", "User corrected Claude's direction",
                m.ts(), clip(safeText, EXCERPT_CHARS));
          }
          if (VAGUE.matcher(trimmed).find()) {
            addFlag(flagsArr, flagPerTypeCount, seenFlagTypesInSession, patternCounts, patternSeverity, patternAspect,
                "vague-wording", "instructions", "medium", "Vague success standard in prompt",
                m.ts(), clip(safeText, EXCERPT_CHARS));
          }
          if (TROUBLE.matcher(trimmed).find() && trimmed.length() < 200 && !hasTgt) {
            addFlag(flagsArr, flagPerTypeCount, seenFlagTypesInSession, patternCounts, patternSeverity, patternAspect,
                "trouble-without-evidence", "instructions", "high", "Reported a bug/error without file path, log, or code snippet",
                m.ts(), clip(safeText, EXCERPT_CHARS));
          }
          if (attrs.path("interrupted").asBoolean(false)) {
            sessionInterrupted++;
          }
        } else if ("assistant_text".equals(kind)) {
          if (RETRACTION.matcher(rawText).find()) {
            addFlag(flagsArr, flagPerTypeCount, seenFlagTypesInSession, patternCounts, patternSeverity, patternAspect,
                "retraction", "reasoning", "medium", "Claude retracted or apologized for an earlier statement",
                m.ts(), clip(safeText, EXCERPT_CHARS));
          }
          if (attrs.has("api_error") || attrs.has("api_error_status")) {
            sessionApiErrors++;
          }
        } else if ("tool_use".equals(kind)) {
          sessionToolCalls++;
          String tool = m.toolName() != null ? m.toolName() : "unknown";
          toolCallsByName.merge(tool, 1, Integer::sum);
          if (m.toolUseId() != null) {
            toolNameById.put(m.toolUseId(), tool);
          }
          if ("Bash".equals(tool) && BUILTIN_SHELL.matcher(extractBashCommand(rawText)).find()) {
            builtinShellCount++;
          }
        } else if ("tool_result".equals(kind)) {
          if ("error".equals(m.subtype())) {
            sessionToolErrors++;
            String tool = toolNameById.getOrDefault(m.toolUseId(), "unknown");
            toolErrorsByName.merge(tool, 1, Integer::sum);
          }
          if (m.contentBytes() >= 50_000) {
            largeResultsCount++;
          }
          if (INJECTION_PATTERN.matcher(rawText).find()) {
            String nextAnswer = findNextAssistantAnswer(ordered, i + 1);
            addFlag(flagsArr, flagPerTypeCount, seenFlagTypesInSession, patternCounts, patternSeverity, patternAspect,
                "injection-suspected", "security", "high",
                "Instruction-like pattern inside tool result" + (nextAnswer != null ? " | next answer: " + clip(maskSecrets(nextAnswer), 160) : ""),
                m.ts(), clip(safeText, 180));
          }
        } else if ("system".equals(kind) && "compact_boundary".equals(m.subtype())) {
          sessionCompactions++;
        }
      }

      // Session-level aggregate flags
      if (builtinShellCount >= 5) {
        addFlag(flagsArr, flagPerTypeCount, seenFlagTypesInSession, patternCounts, patternSeverity, patternAspect,
            "shell-for-builtin", "tools", "low", builtinShellCount + " shell commands could use built-in Read/Grep/Glob tools",
            session.startedAt(), null);
      }
      if (largeResultsCount > 0) {
        addFlag(flagsArr, flagPerTypeCount, seenFlagTypesInSession, patternCounts, patternSeverity, patternAspect,
            "large-results", "tools", "medium", largeResultsCount + " tool result(s) exceeded 50 KB",
            session.startedAt(), null);
      }
      if (sessionCompactions > 0) {
        addFlag(flagsArr, flagPerTypeCount, seenFlagTypesInSession, patternCounts, patternSeverity, patternAspect,
            "context-compacted", "model", "medium", "Conversation compacted " + sessionCompactions + " time(s)",
            session.startedAt(), null);
      }
      if (sessionInterrupted > 0) {
        addFlag(flagsArr, flagPerTypeCount, seenFlagTypesInSession, patternCounts, patternSeverity, patternAspect,
            "interrupted", "reasoning", "low", "User interrupted work " + sessionInterrupted + " time(s)",
            session.startedAt(), null);
      }
      if (sessionApiErrors > 0) {
        addFlag(flagsArr, flagPerTypeCount, seenFlagTypesInSession, patternCounts, patternSeverity, patternAspect,
            "api-errors", "reasoning", "low", sessionApiErrors + " API error(s) occurred",
            session.startedAt(), null);
      }
      for (Map.Entry<String, Integer> e : toolCallsByName.entrySet()) {
        int calls = e.getValue();
        int errs = toolErrorsByName.getOrDefault(e.getKey(), 0);
        if (calls >= 5 && (double) errs / calls >= 0.2) {
          addFlag(flagsArr, flagPerTypeCount, seenFlagTypesInSession, patternCounts, patternSeverity, patternAspect,
              "tool-error-rate", "tools", "medium",
              e.getKey() + " failed " + errs + "/" + calls + " times",
              session.startedAt(), null);
        }
      }

      long totalOut = usageList.stream().mapToLong(UsageRecord::outputTokens).sum();
      long totalCacheR = usageList.stream().mapToLong(UsageRecord::cacheReadTokens).sum();
      long totalInAll = usageList.stream().mapToLong(u -> u.inputTokens() + u.cacheReadTokens() + u.cacheCreationTokens()).sum();
      long totalThinking = usageList.stream().mapToLong(UsageRecord::thinkingTokens).sum();
      if (totalInAll >= 200_000 && (double) totalCacheR / totalInAll < 0.5) {
        addFlag(flagsArr, flagPerTypeCount, seenFlagTypesInSession, patternCounts, patternSeverity, patternAspect,
            "low-cache-hit", "model", "medium",
            String.format(Locale.ROOT, "Cache hit ratio %.0f%% over %,d input tokens", (100.0 * totalCacheR / totalInAll), totalInAll),
            session.startedAt(), null);
      }
      if (totalOut >= 20_000 && (double) totalThinking / totalOut >= 0.6) {
        addFlag(flagsArr, flagPerTypeCount, seenFlagTypesInSession, patternCounts, patternSeverity, patternAspect,
            "high-thinking-share", "model", "low",
            String.format(Locale.ROOT, "Thinking was %.0f%% of %,d output tokens", (100.0 * totalThinking / totalOut), totalOut),
            session.startedAt(), null);
      }

      for (String flagType : seenFlagTypesInSession) {
        patternSessions.merge(flagType, 1, Integer::sum);
      }

      ObjectNode metrics = sessionNode.putObject("metrics");
      metrics.put("workPrompts", sessionWorkPrompts);
      metrics.put("toolCalls", sessionToolCalls);
      metrics.put("toolErrors", sessionToolErrors);
      metrics.put("outputTokens", totalOut);
      metrics.put("compactions", sessionCompactions);
      sessionsOut.add(sessionNode);
    }

    int sessionCount = candidates.size();
    ObjectNode ratesNode = JSON.createObjectNode();
    if (totalWorkPrompts > 0) {
      ratesNode.put("missing-criteria", round3((double) (totalWorkPrompts - withCriteria) / totalWorkPrompts));
      ratesNode.put("missing-constraint", round3((double) (totalWorkPrompts - withConstraint) / totalWorkPrompts));
      ratesNode.put("missing-target", round3((double) (totalWorkPrompts - withTarget) / totalWorkPrompts));
    }
    for (Map.Entry<String, Integer> e : patternCounts.entrySet()) {
      String id = e.getKey();
      int count = e.getValue();
      double denom = isPromptRate(id) ? Math.max(1, totalWorkPrompts) / 10.0 : Math.max(1, sessionCount);
      ratesNode.put(id, round3(count / denom));
    }

    ObjectNode scope = JSON.createObjectNode();
    scope.put("accountId", req.accountId() != null ? req.accountId() : "");
    scope.put("targetKind", targetKind);
    if (req.sessionId() != null && !req.sessionId().isBlank()) {
      scope.put("sessionId", req.sessionId());
    }
    if (sinceMs != null) {
      scope.put("since", Instant.ofEpochMilli(sinceMs).toString());
    } else {
      scope.putNull("since");
    }
    scope.put("until", Instant.ofEpochMilli(nowMs).toString());
    scope.put("sessionCount", sessionCount);

    ObjectNode profile = scope.putObject("promptProfile");
    profile.put("workPrompts", totalWorkPrompts);
    profile.put("withCriteria", withCriteria);
    profile.put("withConstraint", withConstraint);
    profile.put("withTarget", withTarget);

    ObjectNode tokensNode = scope.putObject("tokensByModel");
    tokensByModel.forEach((model, agg) -> {
      ObjectNode mNode = tokensNode.putObject(model);
      mNode.put("messages", agg[0]);
      mNode.put("inputTokens", agg[1]);
      mNode.put("outputTokens", agg[2]);
      mNode.put("cacheReadTokens", agg[3]);
      mNode.put("cacheCreationTokens", agg[4]);
    });
    scope.set("rates", ratesNode);

    ArrayNode patternsArr = JSON.createArrayNode();
    List<String> sortedTypes = new ArrayList<>(patternCounts.keySet());
    sortedTypes.sort(
        Comparator.comparing((String t) -> !"security".equals(patternAspect.get(t)))
            .thenComparing(Comparator.comparingInt((String t) -> patternSessions.getOrDefault(t, 0)).reversed())
            .thenComparing(Comparator.comparingInt((String t) -> patternCounts.getOrDefault(t, 0)).reversed()));
    for (String t : sortedTypes) {
      ObjectNode p = patternsArr.addObject();
      p.put("type", t);
      p.put("aspect", patternAspect.getOrDefault(t, "instructions"));
      p.put("severity", patternSeverity.getOrDefault(t, "medium"));
      p.put("sessions", patternSessions.getOrDefault(t, 0));
      p.put("count", patternCounts.getOrDefault(t, 0));
    }

    ObjectNode root = JSON.createObjectNode();
    root.set("scope", scope);
    root.set("patterns", patternsArr);
    root.set("sessions", sessionsOut);

    // Optional baseline comparison against the latest saved run for the same target.
    JsonNode baseline = findLatestRun(home, targetKind, req.sessionId());
    if (baseline != null) {
      root.set("comparison", buildComparison(baseline, ratesNode, totalWorkPrompts, sessionCount));
    }
    return root;
  }

  /** Whether a record is a prompt a person gave the main thread, and neither a command nor a notice of Claude Code's. */
  public static boolean isHumanPrompt(MessageRecord m) {
    if (!"user_prompt".equals(m.kind()) || !MessageRecord.MAIN_AGENT.equals(m.agentId())) {
      return false;
    }
    String text = m.preview() == null ? "" : m.preview().strip();
    if (text.isEmpty()
        || text.startsWith("<command-name>")
        || text.startsWith("<task-notification>")
        || text.startsWith("<local-command-")) {
      return false;
    }
    JsonNode attributes = SessionSummary.attributes(m);
    String source = attributes.path("prompt_source").asText("");
    return !attributes.path("compact_summary").asBoolean(false)
        && (source.isEmpty() || PROMPTED.contains(source) || "human".equals(attributes.path("origin").asText("")));
  }

  private static Long resolveSince(Request req, long nowMs) {
    if (req.sinceIso() != null && !req.sinceIso().isBlank()) {
      String raw = req.sinceIso().strip();
      try {
        return java.time.LocalDate.parse(raw).atStartOfDay(java.time.ZoneId.systemDefault()).toInstant().toEpochMilli();
      } catch (Exception ignored) {
        try {
          return Instant.parse(raw).toEpochMilli();
        } catch (Exception ignored2) {
          return null;
        }
      }
    }
    if (req.days() != null && req.days() > 0) {
      return nowMs - (long) req.days() * 86_400_000L;
    }
    return null;
  }

  private static JsonNode findLatestRun(Path home, String targetKind, String sessionId) {
    if (home == null) return null;
    Path runsDir = home.resolve("prompt-coach").resolve("runs");
    if (!Files.isDirectory(runsDir)) return null;
    JsonNode latest = null;
    String latestUntil = "";
    try (DirectoryStream<Path> files = Files.newDirectoryStream(runsDir, "*.json")) {
      for (Path f : files) {
        try {
          JsonNode run = JSON.readTree(Files.readString(f));
          JsonNode target = run.path("target");
          boolean match =
              targetKind.equals(target.path("kind").asText(""))
                  && ("all".equals(targetKind) || (sessionId != null && sessionId.equals(target.path("sessionId").asText(""))));
          String until = run.path("until").asText("");
          if (match && (latest == null || until.compareTo(latestUntil) > 0)) {
            latest = run;
            latestUntil = until;
          }
        } catch (IOException ignored) {
          // Skip unreadable run.
        }
      }
    } catch (IOException ignored) {
      return null;
    }
    return latest;
  }

  private static ObjectNode buildComparison(JsonNode baseline, ObjectNode nowRates, int workPrompts, int sessions) {
    ObjectNode cmp = JSON.createObjectNode();
    cmp.put("previousUntil", baseline.path("until").asText(""));
    ArrayNode items = cmp.putArray("findings");
    boolean tooLittle = workPrompts < 5 || ("all".equals(baseline.path("target").path("kind").asText("")) && sessions < 2);
    JsonNode prevRates = baseline.path("rates");
    for (JsonNode f : baseline.path("findings")) {
      String id = f.path("id").asText("");
      if (id.isEmpty()) continue;
      double before = prevRates.path(id).asDouble(0);
      double now = nowRates.path(id).asDouble(0);
      String verdict;
      if (tooLittle) {
        verdict = "too-little";
      } else if (before > 0 && now <= before * 0.75) {
        verdict = "improved";
      } else if (before > 0 && now >= before * 1.25) {
        verdict = "worse";
      } else if (before == 0 && now > 0) {
        verdict = "worse";
      } else {
        verdict = "unchanged";
      }
      ObjectNode row = items.addObject();
      row.put("id", id);
      row.put("title", f.path("title").asText(id));
      row.put("then", before);
      row.put("now", now);
      row.put("verdict", verdict);
    }
    return cmp;
  }

  private static void addFlag(
      ArrayNode flagsArr,
      Map<String, Integer> perTypeCount,
      Set<String> seenInSession,
      Map<String, Integer> patternCounts,
      Map<String, String> patternSeverity,
      Map<String, String> patternAspect,
      String type,
      String aspect,
      String severity,
      String detail,
      Long ts,
      String excerpt) {
    seenInSession.add(type);
    patternCounts.merge(type, 1, Integer::sum);
    patternSeverity.putIfAbsent(type, severity);
    patternAspect.putIfAbsent(type, aspect);
    int cur = perTypeCount.getOrDefault(type, 0);
    if (cur >= MAX_FLAGS_PER_TYPE) return;
    perTypeCount.put(type, cur + 1);
    ObjectNode node = flagsArr.addObject();
    node.put("type", type);
    node.put("aspect", aspect);
    node.put("severity", severity);
    node.put("detail", detail);
    if (ts != null) node.put("at", Instant.ofEpochMilli(ts).toString());
    if (excerpt != null && !excerpt.isEmpty()) node.put("excerpt", excerpt);
  }

  /** Whether a prompt only says to go on, and asks for no work of its own. */
  public static boolean isApproval(String text) {
    if (text.length() > 40) return false;
    String[] parts = text.split("[、,。.!！?？\\n]+");
    int count = 0;
    for (String p : parts) {
      String t = p.trim();
      if (t.isEmpty()) continue;
      count++;
      if (!APPROVAL_PIECE.matcher(t).matches()) return false;
    }
    return count > 0;
  }

  /** Whether a prompt sets Claude right about what it just did. */
  public static boolean isCorrection(String text) {
    return CORRECTION.matcher(text.strip()).find();
  }

  private static boolean isPromptRate(String id) {
    return Set.of("user-correction", "vague-wording", "trouble-without-evidence", "short-prompt-big-task", "repeated-prompt", "clarification-asked")
        .contains(id);
  }

  private static String extractBashCommand(String raw) {
    try {
      JsonNode node = JSON.readTree(raw);
      return node.path("command").asText("");
    } catch (Exception e) {
      return raw;
    }
  }

  private static String findNextAssistantAnswer(List<MessageRecord> ordered, int startIndex) {
    for (int j = startIndex; j < Math.min(ordered.size(), startIndex + 6); j++) {
      if ("assistant_text".equals(ordered.get(j).kind())) {
        return ordered.get(j).preview();
      }
    }
    return null;
  }

  private static int countMatches(Pattern p, String text) {
    int c = 0;
    Matcher m = p.matcher(text);
    while (m.find()) c++;
    return c;
  }

  /** Masks known secret patterns down to a short prefix + `****` so no secret value ever leaves analysis. */
  public static String maskSecrets(String text) {
    if (text == null || text.isEmpty()) return "";
    Matcher m = SECRET_PATTERN.matcher(text);
    StringBuilder sb = new StringBuilder();
    while (m.find()) {
      String hit = m.group();
      if ("[REDACTED]".equals(hit)) {
        m.appendReplacement(sb, Matcher.quoteReplacement("[REDACTED]"));
      } else if (hit.startsWith("-----BEGIN")) {
        m.appendReplacement(sb, Matcher.quoteReplacement("[PRIVATE KEY ****]"));
      } else {
        int keep = Math.min(4, hit.length());
        m.appendReplacement(sb, Matcher.quoteReplacement(hit.substring(0, keep) + "****"));
      }
    }
    m.appendTail(sb);
    return sb.toString();
  }

  private static String clip(String text, int max) {
    if (text == null) return "";
    return text.length() <= max ? text : text.substring(0, max) + "…";
  }

  private static double round3(double v) {
    return Math.round(v * 1000.0) / 1000.0;
  }
}
