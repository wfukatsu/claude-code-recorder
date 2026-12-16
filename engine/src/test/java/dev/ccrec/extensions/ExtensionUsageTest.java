package dev.ccrec.extensions;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.fasterxml.jackson.databind.JsonNode;
import dev.ccrec.cli.SkillUsage;
import dev.ccrec.extensions.ExtensionUsage.How;
import dev.ccrec.extensions.ExtensionUsage.Signal;
import dev.ccrec.extensions.ExtensionUsage.Use;
import dev.ccrec.model.MessageRecord;
import dev.ccrec.model.SessionRecord;
import dev.ccrec.store.RecordStore;
import java.lang.reflect.Proxy;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.function.Function;
import org.junit.jupiter.api.Test;

class ExtensionUsageTest {

  private static final long DAY = 86_400_000L;
  private static final long NOW = System.currentTimeMillis();

  private final Map<String, SessionRecord> sessions = new LinkedHashMap<>();
  private final Map<String, List<MessageRecord>> messages = new HashMap<>();
  private final Map<String, String> contents = new HashMap<>();
  private final List<String> contentsRead = new ArrayList<>();
  /** When the records added from here on happened; null for when their session started. */
  private Long at;

  @Test
  void countsCallsAndNotResponses() {
    session("s1", NOW);
    skill("s1", "main", "tidy");
    skill("s1", "main", "tidy");
    for (int i = 0; i < 5; i++) {
      response("s1", "main", "tidy", "m" + i);
    }
    Use use = only(How.SKILL);
    assertEquals("tidy", use.name());
    assertEquals(2, use.count());
    assertEquals(Map.of("s1", 2), use.sessions());
    assertTrue(all(How.ATTRIBUTED).stream().allMatch(u -> u.name().equals("tidy")));
  }

  @Test
  void aResponsePutDownToASkillWithoutACallHasNoCount() {
    session("s1", NOW);
    response("s1", "main", "tidy", "m1");
    assertEquals(List.of(), all(How.SKILL));
    Use use = only(How.ATTRIBUTED);
    assertEquals("tidy", use.name());
    assertEquals(0, use.count());
    assertEquals(Set.of("s1"), use.sessions().keySet());
    assertEquals(NOW, use.lastAt());
  }

  @Test
  void tellsSkillsOfOneNameApartByTheFolderRecordedAfterTheCall() {
    session("s1", NOW);
    skill("s1", "main", "deploy");
    base("s1", "main", "/home/me/.claude/skills/deploy");
    skill("s1", "main", "deploy");
    skill("s1", "main", "deploy");
    base("s1", "main", "/work/shop/.claude/skills/deploy");
    Map<String, Long> byPath = counts(How.SKILL);
    assertEquals(
        Map.of("/home/me/.claude/skills/deploy", 1L, "/work/shop/.claude/skills/deploy", 1L, "null", 1L), byPath);
  }

  @Test
  void callsMadeAtOnceAreMatchedByTheFolderName() {
    session("s1", NOW);
    skill("s1", "main", "one");
    skill("s1", "main", "kit:two");
    base("s1", "main", "/x/skills/one");
    base("s1", "main", "/x/skills/two");
    assertEquals(Map.of("/x/skills/one", 1L, "/x/skills/two", 1L), counts(How.SKILL));
    assertEquals("/x/skills/one", all(How.SKILL).stream().filter(u -> u.name().equals("one")).findFirst().orElseThrow().path());
  }

  @Test
  void subagentsRunningSideBySideAreKeptApart() {
    session("s1", NOW);
    skill("s1", "a1", "deploy");
    skill("s1", "a2", "deploy");
    base("s1", "a2", "/two/skills/deploy");
    base("s1", "a1", "/one/skills/deploy");
    assertEquals(Map.of("/one/skills/deploy", 1L, "/two/skills/deploy", 1L), counts(How.SKILL));
  }

  @Test
  void aTypedSkillIsToldByItsFolderToo() {
    session("s1", NOW);
    typed("s1", "/deploy");
    base("s1", "main", "/x/skills/deploy");
    typed("s1", "/make");
    assertEquals(Map.of("/x/skills/deploy", 1L, "null", 1L), counts(How.TYPED));
  }

  @Test
  void theVersionsOfAPluginAreOne() {
    session("s1", NOW);
    skill("s1", "main", "kit:review");
    base("s1", "main", "/home/me/.claude/plugins/cache/market/kit/1.0.0/skills/review");
    skill("s1", "main", "kit:review");
    base("s1", "main", "/home/me/.claude/plugins/cache/market/kit/2.0.0/skills/review");
    assertEquals(2, only(How.SKILL).count());
  }

  @Test
  void countsSubagentsByTheirTypeUnderEitherToolName() {
    session("s1", NOW);
    tool("s1", "main", "Agent", "{\"prompt\":\"look\",\"subagent_type\":\"Explore\"}");
    tool("s1", "main", "Agent", "{\"prompt\":\"do\"}");
    tool("s1", "main", "Task", "{\"prompt\":\"do\"}");
    tool("s1", "main", "Bash", "{\"command\":\"ls\"}");
    Map<String, Long> byName = new HashMap<>();
    all(How.AGENT).forEach(u -> byName.put(u.name(), u.count()));
    assertEquals(Map.of("Explore", 1L, "general-purpose", 2L), byName);
  }

  @Test
  void aCallCopiedToASubagentIsCountedOnce() {
    session("s1", NOW);
    call("s1", "main", "Agent", "{\"subagent_type\":\"Explore\"}", "t1");
    call("s1", "a1", "Agent", "{\"subagent_type\":\"Explore\"}", "t1");
    call("s1", "a1", "Agent", "{\"subagent_type\":\"Explore\"}", "t2");
    assertEquals(2, only(How.AGENT).count());
    session("s2", NOW);
    call("s2", "main", "Skill", "{\"skill\":\"tidy\"}", "t3");
    base("s2", "main", "/x/skills/tidy");
    call("s2", "a1", "Skill", "{\"skill\":\"tidy\"}", "t3");
    base("s2", "a1", "/x/skills/tidy");
    assertEquals(Map.of("/x/skills/tidy", 1L), counts(How.SKILL));
  }

  @Test
  void countsEachFileLoadedAtTheStart() {
    session("s1", NOW);
    context(
        "s1",
        "instructions",
        "{\"type\":\"instructions\",\"files\":[{\"type\":\"User\",\"path\":\"/h/.claude/CLAUDE.md\",\"content\":\"x\"},"
            + "{\"type\":\"AutoMem\",\"path\":\"/h/memory/MEMORY.md\",\"content\":\"x\"},"
            + "{\"type\":\"Project\",\"path\":\"/p/.claude/rules/style.md\",\"content\":\"x\"}]}");
    assertEquals("/h/.claude/CLAUDE.md", only(How.INSTRUCTIONS).path());
    assertEquals("/p/.claude/rules/style.md", only(How.RULE).path());
    assertTrue(usage(0).signals().contains(Signal.RULE_AT_START));
  }

  @Test
  void countsWhatIsLoadedOnTheWay() {
    session("s1", NOW);
    context(
        "s1",
        "nested_memory",
        "{\"type\":\"nested_memory\",\"path\":\"/p/.claude/rules/java.md\",\"content\":{\"isRule\":true,\"globs\":[\"*.java\"]}}");
    context("s1", "nested_memory", "{\"type\":\"nested_memory\",\"path\":\"/p/api/CLAUDE.md\",\"content\":{}}");
    assertEquals("/p/.claude/rules/java.md", only(How.RULE).path());
    assertEquals("/p/api/CLAUDE.md", only(How.INSTRUCTIONS).path());
  }

  @Test
  void readsTheWholeTextOfACutRecordAndOnlyOnce() {
    String whole =
        "{\"type\":\"instructions\",\"files\":[{\"type\":\"User\",\"path\":\"/h/CLAUDE.md\",\"content\":\"" + "x".repeat(2000) + "\"}]}";
    for (String id : List.of("s1", "s2")) {
      session(id, NOW);
      context(id, "instructions", whole);
    }
    ExtensionUsage usage = usage(0);
    assertEquals(2, usage.uses().get(0).count());
    assertEquals(1, contentsRead.size());
  }

  @Test
  void claudeCodesOwnCommandsAndSummariesAreNotCounted() {
    session("s1", NOW);
    typed("s1", "/clear");
    add("s1", "main", "user_prompt", null, null, "<command-name>/deploy</command-name> and so on", "{\"compact_summary\":true}");
    assertEquals(List.of(), all(How.TYPED));
  }

  @Test
  void aSessionCountsWhenItsLastActivityIsInThePeriod() {
    session("old", NOW - 40 * DAY, NOW - 31 * DAY);
    skill("old", "main", "old");
    session("across", NOW - 40 * DAY, NOW - 2 * DAY);
    at = NOW - 2 * DAY;
    skill("across", "main", "across");
    ExtensionUsage usage = usage(30);
    assertEquals(List.of("across"), usage.uses().stream().map(Use::name).toList());
    assertEquals(List.of("across"), usage.sessions().stream().map(SessionRecord::sessionId).toList());
  }

  @Test
  void onlyWhatHappenedInThePeriodCounts() {
    session("s1", NOW - 40 * DAY, NOW - DAY);
    at = NOW - 35 * DAY;
    skill("s1", "main", "before");
    skill("s1", "main", "both");
    response("s1", "main", "before", "m1");
    context("s1", "instructions", "{\"files\":[{\"type\":\"User\",\"path\":\"/h/CLAUDE.md\"}]}");
    at = NOW - 2 * DAY;
    skill("s1", "main", "both");
    response("s1", "main", null, "m2");
    ExtensionUsage usage = usage(30);
    assertEquals(List.of("both"), usage.uses().stream().map(Use::name).toList());
    assertEquals(1, usage.uses().get(0).count());
    assertEquals(NOW - 2 * DAY, usage.uses().get(0).lastAt());
    assertEquals(Map.of("s1", 1), usage.uses().get(0).sessions());
    assertEquals(Set.of(Signal.TOOL_USE), usage.signals());
    assertEquals(Set.of("both"), usage.spent().keySet());
    assertEquals(NOW - 2 * DAY, usage.spent().get("both").path("lastAt").asLong());
  }

  @Test
  void aResponseInThePeriodIsPutDownToTheSkillCalledBeforeIt() {
    session("s1", NOW - 40 * DAY, NOW - DAY);
    at = NOW - 35 * DAY;
    skill("s1", "main", "tidy");
    response("s1", "main", null, "m1");
    at = NOW - 2 * DAY;
    response("s1", "main", null, "m2");
    ExtensionUsage usage = usage(30);
    assertEquals(List.of(), usage.uses());
    assertEquals(1, usage.spent().get("tidy").path("messages").asInt());
  }

  @Test
  void aCopyOfACallMadeBeforeThePeriodIsNotCounted() {
    session("s1", NOW - 40 * DAY, NOW - DAY);
    at = NOW - 35 * DAY;
    call("s1", "main", "Agent", "{\"subagent_type\":\"Explore\"}", "t1");
    at = NOW - 2 * DAY;
    call("s1", "a1", "Agent", "{\"subagent_type\":\"Explore\"}", "t1");
    assertEquals(List.of(), usage(30).uses());
  }

  @Test
  void aSessionResumedLatelyCountsHoweverManyStartedAfterIt() {
    // As the store gives them: the last started first.
    for (int i = 0; i < 3; i++) {
      session("quiet" + i, NOW - (40 + i) * DAY);
    }
    session("resumed", NOW - 90 * DAY, NOW - DAY);
    at = NOW - DAY;
    skill("resumed", "main", "tidy");
    ExtensionUsage usage = usage(30, 2);
    assertEquals(List.of("tidy"), usage.uses().stream().map(Use::name).toList());
    assertFalse(usage.capped());
    assertEquals(List.of("resumed", "quiet0"), usage(0, 2).sessions().stream().map(SessionRecord::sessionId).toList());
    assertTrue(usage(0, 2).capped());
    JsonNode bySkill = SkillUsage.aggregate(store(), "me", 0, true, 2, Function.identity());
    assertTrue(bySkill.path("capped").asBoolean());
    assertEquals(2, bySkill.path("sessionsScanned").asInt());
  }

  @Test
  void saysWhichKindsOfRecordThereWere() {
    session("s1", NOW);
    tool("s1", "main", "Bash", "{}");
    context("s1", "instructions", "{\"files\":[{\"type\":\"User\",\"path\":\"/h/CLAUDE.md\"}]}");
    assertEquals(Set.of(Signal.TOOL_USE, Signal.INSTRUCTIONS), usage(0).signals());
  }

  @Test
  void saysWhenThereAreMoreSessionsThanItReads() {
    for (int i = 0; i < 4; i++) {
      session("s" + i, NOW - i * DAY);
    }
    assertTrue(usage(0, 3).capped());
    assertFalse(usage(0, 4).capped());
    assertFalse(usage(2, 3).capped());
  }

  @Test
  void theCostOfASkillIsTheOneTheUsageScreenShows() {
    session("s1", NOW);
    skill("s1", "main", "tidy");
    response("s1", "main", null, "m1");
    response("s1", "main", "tidy", "m2");
    JsonNode shown = SkillUsage.aggregate(store(), "me", 0, true, 10, Function.identity()).path("skills").get(0);
    assertTrue(shown.path("estCostUsd").asDouble() > 0);
    assertEquals(1, shown.path("inferredMessages").asInt());
    assertEquals(shown, usage(0).spent().get("tidy"));
  }

  @Test
  void withoutAnAccountThereIsNothing() {
    session("s1", NOW);
    assertEquals(List.of(), ExtensionUsage.of(store(), null, 0, 10, Function.identity()).uses());
  }

  @Test
  void inputThatIsNotJsonIsPassedOver() {
    session("s1", NOW);
    tool("s1", "main", "Agent", "{cut");
    tool("s1", "main", "Skill", "{cut");
    context("s1", "instructions", "{cut");
    assertEquals(List.of(), usage(0).uses());
    assertNull(usage(0).spent().get(""));
  }

  // ---- records ------------------------------------------------------------------------------

  private void session(String id, long startedAt) {
    session(id, startedAt, null);
  }

  private void session(String id, long startedAt, Long endedAt) {
    sessions.put(
        id,
        new SessionRecord(
            "me", startedAt, id, null, null, "/p", null, null, null, id, endedAt, null, null, null, null, null, null));
    messages.put(id, new ArrayList<>());
  }

  private void skill(String session, String agent, String name) {
    tool(session, agent, "Skill", "{\"skill\":\"" + name + "\"}");
  }

  private void tool(String session, String agent, String tool, String input) {
    add(session, agent, "tool_use", null, tool, input, null);
  }

  private void call(String session, String agent, String tool, String input, String toolUseId) {
    message(session, agent, "tool_use", null, tool, input, null, null, null, toolUseId);
  }

  private void base(String session, String agent, String path) {
    add(session, agent, "user_meta", null, null, "Base directory for this skill: " + path + "\n\n# Skill", null);
  }

  private void typed(String session, String command) {
    add(session, "main", "user_prompt", null, null, "<command-name>" + command + "</command-name>", null);
  }

  private void context(String session, String subtype, String json) {
    add(session, "main", "context", subtype, null, json, null);
  }

  private void response(String session, String agent, String skill, String messageId) {
    message(session, agent, "text", null, null, "ok", skill == null ? null : "{\"skill\":\"" + skill + "\"}", messageId, 100L);
  }

  private void add(String session, String agent, String kind, String subtype, String tool, String text, String attributes) {
    message(session, agent, kind, subtype, tool, text, attributes, null, null);
  }

  private void message(
      String session, String agent, String kind, String subtype, String tool, String text, String attributes, String messageId, Long tokens) {
    message(session, agent, kind, subtype, tool, text, attributes, messageId, tokens, null);
  }

  private void message(
      String session, String agent, String kind, String subtype, String tool, String text, String attributes, String messageId, Long tokens,
      String toolUseId) {
    List<MessageRecord> list = messages.get(session);
    String hash = "h" + text.hashCode();
    contents.put(hash, text);
    list.add(
        new MessageRecord(
            session, agent, list.size(), 0, "me", kind, subtype, at != null ? at : sessions.get(session).startedAt(), null, null, messageId,
            "claude-opus-5-5", tool, toolUseId, hash, text.length(), text.substring(0, Math.min(1000, text.length())), tokens,
            tokens, null, null, null, null, null, null, null, attributes));
  }

  // ---- what came of them --------------------------------------------------------------------

  private ExtensionUsage usage(int days) {
    return usage(days, 1000);
  }

  private ExtensionUsage usage(int days, int most) {
    return ExtensionUsage.of(store(), "me", days, most, Function.identity());
  }

  private List<Use> all(How how) {
    return usage(0).uses().stream().filter(u -> u.how() == how).toList();
  }

  private Use only(How how) {
    List<Use> uses = all(how);
    assertEquals(1, uses.size(), uses.toString());
    return uses.get(0);
  }

  private Map<String, Long> counts(How how) {
    Map<String, Long> counts = new HashMap<>();
    all(how).forEach(u -> counts.merge(String.valueOf(u.path()), u.count(), Long::sum));
    return counts;
  }

  /** Only what the aggregation asks a store for; anything else fails. */
  private RecordStore store() {
    contentsRead.clear();
    return (RecordStore)
        Proxy.newProxyInstance(
            RecordStore.class.getClassLoader(),
            new Class<?>[] {RecordStore.class},
            (proxy, method, args) ->
                switch (method.getName()) {
                  case "sessions" -> sessions.values().stream().limit((int) args[1]).toList();
                  case "usageMessages" -> messages.get((String) args[0]);
                  case "content" -> {
                    contentsRead.add((String) args[0]);
                    yield Optional.ofNullable(contents.get((String) args[0]));
                  }
                  default -> throw new UnsupportedOperationException(method.getName());
                });
  }
}
