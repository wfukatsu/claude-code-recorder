package dev.ccrec.extensions;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import dev.ccrec.extensions.ExtensionUsage.How;
import dev.ccrec.extensions.ExtensionUsage.Signal;
import dev.ccrec.extensions.ExtensionUsage.Use;
import dev.ccrec.model.SessionRecord;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.EnumSet;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class ExtensionReportTest {

  private static final ObjectMapper JSON = new ObjectMapper();

  @TempDir Path dir;
  private Path home;
  private Path config;
  private Path shop;
  private ExtensionReport report;
  private final List<Use> uses = new ArrayList<>();
  private final Map<String, JsonNode> spent = new HashMap<>();
  private Set<Signal> signals = EnumSet.allOf(Signal.class);
  private Set<String> excluded = Set.of();

  @BeforeEach
  void folders() throws IOException {
    home = Files.createDirectories(dir.resolve("home"));
    config = Files.createDirectories(home.resolve(".claude"));
    shop = Files.createDirectories(dir.resolve("shop"));
    Files.createDirectories(shop.resolve(".git"));
    report = new ExtensionReport(new ExtensionReport.Places(config, home, dir.resolve("managed")));
  }

  @Test
  void aUseGoesToTheItemItNamesAndTheRestHaveNone() throws IOException {
    skill(config, "tidy");
    skill(config, "idle");
    use(How.SKILL, "tidy", null, 3, 50);
    JsonNode usage = usage();
    JsonNode tidy = usage.path("usage").path(id("tidy"));
    assertEquals("used", tidy.path("usage").asText());
    assertEquals(3, tidy.path("count").asInt());
    assertEquals(50, tidy.path("lastAt").asLong());
    assertEquals("s1", tidy.path("sessions").get(0).path("id").asText());
    assertEquals("Session s1", usage.path("sessions").path("s1").path("title").asText());
    assertEquals("none", usage.path("usage").path(id("idle")).path("usage").asText());
    assertEquals(0, usage.path("items").size());
  }

  @Test
  void aTypedNameIsASkillsWhenThereIsSuchASkillAndElseACommands() throws IOException {
    skill(config, "tidy");
    write(config.resolve("commands/make.md"), "x");
    use(How.TYPED, "tidy", null, 1, 1);
    use(How.TYPED, "make", null, 2, 1);
    use(How.TYPED, "gone-skill", "/old/skills/gone-skill", 4, 1);
    use(How.TYPED, "gone-command", null, 5, 1);
    JsonNode usage = usage();
    assertEquals(1, usage.path("usage").path(id("tidy")).path("count").asInt());
    assertEquals(2, usage.path("usage").path(id("make")).path("count").asInt());
    assertEquals("skill", recorded(usage, "gone-skill").path("kind").asText());
    assertEquals("command", recorded(usage, "gone-command").path("kind").asText());
  }

  @Test
  void aUseOfWhatIsGoneIsKeptAsRecordedOnly() {
    use(How.SKILL, "removed", null, 3, 70);
    use(How.SKILL, "removed", "/old/.claude/skills/removed", 1, 90);
    JsonNode usage = usage();
    JsonNode item = recorded(usage, "removed");
    assertEquals("recorded", item.path("installed").asText());
    JsonNode of = usage.path("usage").path(item.path("id").asText());
    assertEquals("used", of.path("usage").asText());
    assertEquals(4, of.path("count").asInt());
    assertEquals(90, of.path("lastAt").asLong());
  }

  @Test
  void theUseOfAnEarlierVersionCountsForTheInstalledOne() throws IOException {
    Path plugin = config.resolve("plugins/cache/market/kit/2.0.0");
    write(plugin.resolve("skills/review/SKILL.md"), "x");
    write(
        config.resolve("plugins/installed_plugins.json"),
        "{\"plugins\":{\"kit@market\":[{\"scope\":\"user\",\"installPath\":\"" + plugin + "\"}]}}");
    use(How.SKILL, "kit:review", config + "/plugins/cache/market/kit/skills/review", 2, 10);
    use(How.SKILL, "kit:review", "/somewhere/kit/skills/review", 1, 20);
    use(How.SKILL, "kit:dropped", config + "/plugins/cache/market/kit/skills/dropped", 1, 10);
    JsonNode usage = usage();
    assertEquals(3, usage.path("usage").path(id("kit:review")).path("count").asInt());
    assertEquals("recorded", recorded(usage, "kit:dropped").path("installed").asText());
  }

  @Test
  void aUseThatCouldBeOfSeveralIsGivenToNone() throws IOException {
    skill(config, "deploy");
    skill(shop.resolve(".claude"), "deploy");
    use(How.SKILL, "deploy", null, 2, 30);
    use(How.SKILL, "deploy", shop.resolve(".claude/skills/deploy").toString(), 1, 20);
    spent.put("deploy", JSON.createObjectNode().put("estCostUsd", 1.5));
    JsonNode usage = usage();
    JsonNode items = list().path("items");
    JsonNode mine = usage.path("usage").path(byScope(items, "personal"));
    JsonNode shops = usage.path("usage").path(byScope(items, "project"));
    assertEquals("undecidable", mine.path("usage").asText());
    assertEquals(0, mine.path("count").asInt());
    assertEquals(2, mine.path("ambiguous").path("count").asInt());
    assertEquals("used", shops.path("usage").asText());
    assertEquals(1, shops.path("count").asInt());
    assertEquals(2, shops.path("ambiguous").path("count").asInt());
    assertTrue(mine.path("spentShared").asBoolean());
    assertFalse(mine.has("spent"));
  }

  @Test
  void aSkillOfAnotherFolderIsNotTakenForTheOneInstalled() throws IOException {
    skill(config, "deploy");
    use(How.SKILL, "deploy", "/gone/.claude/skills/deploy", 1, 20);
    JsonNode usage = usage();
    assertEquals("none", usage.path("usage").path(id("deploy")).path("usage").asText());
    assertEquals("/gone/.claude/skills/deploy", recorded(usage, "deploy").path("path").asText());
  }

  @Test
  void aSkillOnlyResponsesWerePutDownToIsUsedWithoutACount() throws IOException {
    skill(config, "tidy");
    skill(config, "called");
    use(How.ATTRIBUTED, "tidy", null, 0, 40);
    use(How.ATTRIBUTED, "called", null, 0, 40);
    use(How.SKILL, "called", null, 1, 40);
    spent.put("tidy", JSON.createObjectNode().put("estCostUsd", 1.5).put("attributedMessages", 2));
    JsonNode usage = usage().path("usage");
    assertEquals("used_uncounted", usage.path(id("tidy")).path("usage").asText());
    assertEquals(40, usage.path(id("tidy")).path("lastAt").asLong());
    assertEquals(1.5, usage.path(id("tidy")).path("spent").path("estCostUsd").asDouble());
    assertEquals("used", usage.path(id("called")).path("usage").asText());
  }

  @Test
  void withoutTheRecordsThatWouldShowAUseItIsLeftOpen() throws IOException {
    write(config.resolve("rules/java.md"), "---\npaths: \"*.java\"\n---\n");
    write(config.resolve("rules/always.md"), "x");
    write(config.resolve("CLAUDE.md"), "x");
    skill(config, "tidy");
    write(config.resolve("commands/make.md"), "x");
    signals = EnumSet.of(Signal.INSTRUCTIONS, Signal.NESTED_MEMORY, Signal.TOOL_USE);
    agent(config, "helper");

    JsonNode usage = usage().path("usage");
    assertEquals("none", usage.path(id("java")).path("usage").asText());
    assertEquals("undecidable", usage.path(id("always")).path("usage").asText());
    assertEquals("none", usage.path(id("CLAUDE.md")).path("usage").asText());
    assertEquals("none", usage.path(id("helper")).path("usage").asText());
    // Both can be typed, and no typed prompt is there.
    assertEquals("undecidable", usage.path(id("tidy")).path("usage").asText());
    assertEquals("undecidable", usage.path(id("make")).path("usage").asText());

    signals = EnumSet.allOf(Signal.class);
    assertEquals("none", usage().path("usage").path(id("tidy")).path("usage").asText());
    excluded = Set.of("user_prompt");
    assertEquals("undecidable", usage().path("usage").path(id("tidy")).path("usage").asText());

    excluded = Set.of("context/nested_memory", "tool_use");
    usage = usage().path("usage");
    assertEquals("undecidable", usage.path(id("java")).path("usage").asText());
    assertEquals("none", usage.path(id("CLAUDE.md")).path("usage").asText());
    assertEquals("undecidable", usage.path(id("tidy")).path("usage").asText());

    excluded = Set.of("context");
    assertEquals("undecidable", usage().path("usage").path(id("CLAUDE.md")).path("usage").asText());
  }

  @Test
  void whereNoSessionRanNothingIsCalledUnused() throws IOException {
    Path blog = Files.createDirectories(dir.resolve("blog"));
    Files.createDirectories(blog.resolve(".git"));
    skill(shop.resolve(".claude"), "pack");
    skill(blog.resolve(".claude"), "publish");
    Path plugin = config.resolve("plugins/cache/market/kit/1");
    write(plugin.resolve("skills/review/SKILL.md"), "x");
    write(
        config.resolve("plugins/installed_plugins.json"),
        "{\"plugins\":{\"kit@market\":[{\"scope\":\"project\",\"projectPath\":\"" + blog + "\",\"installPath\":\"" + plugin + "\"}]}}");
    JsonNode items = report.list(List.of(shop, blog));
    JsonNode usage = report.usage(recordings(), List.of(shop, blog), excluded).path("usage");
    assertEquals("none", usage.path(item(items, "pack").path("id").asText()).path("usage").asText());
    assertEquals("undecidable", usage.path(item(items, "publish").path("id").asText()).path("usage").asText());
    assertEquals("undecidable", usage.path(item(items, "kit:review").path("id").asText()).path("usage").asText());
  }

  @Test
  void aFileTheRecordsNameAndThatIsThereIsInstalled() throws IOException {
    Path nested = shop.resolve("api/CLAUDE.md");
    write(nested, "api");
    Path secret = shop.resolve("api/secret.txt");
    write(secret, "x");
    use(How.INSTRUCTIONS, null, nested.toString(), 2, 10);
    use(How.INSTRUCTIONS, null, shop.resolve("gone/CLAUDE.md").toString(), 1, 10);
    use(How.INSTRUCTIONS, null, secret.toString(), 1, 10);
    JsonNode usage = usage();
    JsonNode found = item(usage, "api/CLAUDE.md");
    assertEquals("installed", found.path("installed").asText());
    assertEquals("enabled", found.path("enabled").asText());
    assertEquals("project", found.path("scope").asText());
    assertEquals(shop.toString(), found.path("project").asText());
    assertEquals("loaded", usage.path("usage").path(found.path("id").asText()).path("usage").asText());
    assertEquals("api", detail(found.path("id").asText()).path("body").asText());
    for (JsonNode item : usage.path("items")) {
      if (!item.path("id").equals(found.path("id"))) {
        assertEquals("recorded", item.path("installed").asText());
        assertTrue(report.detail(item.path("id").asText(), () -> List.of(shop)).isEmpty());
      }
    }
  }

  @Test
  void aLinkedFileIsFoundByEitherPath() throws IOException {
    write(dir.resolve("shared/CLAUDE.md"), "x");
    Files.createSymbolicLink(config.resolve("CLAUDE.md"), dir.resolve("shared/CLAUDE.md"));
    use(How.INSTRUCTIONS, null, dir.resolve("shared/CLAUDE.md").toRealPath().toString(), 2, 10);
    assertEquals(2, usage().path("usage").path(id("CLAUDE.md")).path("count").asInt());
  }

  @Test
  void aRepositoryDoesNotShowTheNamesInAFolderOutsideItself() throws IOException {
    Path outside = dir.resolve("outside");
    write(outside.resolve("SKILL.md"), "x");
    write(outside.resolve("private.txt"), "x");
    skill(shop.resolve(".claude"), "pack");
    write(shop.resolve(".claude/skills/pack/own.txt"), "x");
    Files.createSymbolicLink(shop.resolve(".claude/skills/trick"), outside);
    Files.createDirectories(config.resolve("skills"));
    Files.createSymbolicLink(config.resolve("skills/mine"), outside);
    JsonNode items = report.list(List.of(shop));
    assertEquals(0, detail(item(items, "trick").path("id").asText()).path("files").size());
    assertEquals("own.txt", detail(item(items, "pack").path("id").asText()).path("files").path(0).path("path").asText());
    assertEquals("private.txt", detail(item(items, "mine").path("id").asText()).path("files").path(0).path("path").asText());
  }

  @Test
  void ofAnotherAccountOnlyTheRecordsAreShown() throws IOException {
    skill(config, "tidy");
    use(How.SKILL, "tidy", null, 3, 50);
    use(How.AGENT, "Explore", null, 1, 50);
    JsonNode usage = report.usage(recordings(), null, excluded);
    assertEquals(2, usage.path("items").size());
    for (JsonNode item : usage.path("items")) {
      assertFalse(item.has("installed"), item.toString());
      assertFalse(item.has("enabled"), item.toString());
    }
  }

  @Test
  void theDetailHasTheBodyAndTheFilesOfASkill() throws IOException {
    skill(config, "tidy");
    write(config.resolve("skills/tidy/scripts/run.sh"), "echo");
    JsonNode detail = detail(id("tidy"));
    assertEquals("---\ndescription: about tidy\n---\nbody", detail.path("body").asText());
    assertEquals("scripts/run.sh", detail.path("files").get(0).path("path").asText());
    assertEquals(1, detail.path("files").size());
    assertTrue(report.detail(config.resolve("skills/tidy/SKILL.md").toString(), List::of).isEmpty());
  }

  @Test
  void anItemIsFoundAgainByAFreshEngine() throws IOException {
    skill(config, "tidy");
    String id = id("tidy");
    ExtensionReport fresh = new ExtensionReport(new ExtensionReport.Places(config, home, dir.resolve("managed")));
    assertTrue(fresh.detail(id, List::of).isPresent());
    Files.delete(config.resolve("skills/tidy/SKILL.md"));
    assertTrue(fresh.detail(id, List::of).isEmpty());
  }

  // -------------------------------------------------------------------------------------------

  private void use(How how, String name, String path, long count, long lastAt) {
    uses.add(new Use(how, name, path, count, lastAt, Map.of("s1", (int) count)));
  }

  private ExtensionUsage recordings() {
    SessionRecord session =
        new SessionRecord("me", 1, "s1", null, null, shop.toString(), null, null, null, "Session s1", null, null, null, null, null, null, null);
    return new ExtensionUsage(List.copyOf(uses), spent, signals, List.of(session), false);
  }

  private JsonNode list() {
    return report.list(List.of(shop));
  }

  private JsonNode usage() {
    return report.usage(recordings(), List.of(shop), excluded);
  }

  private JsonNode detail(String id) {
    return report.detail(id, () -> List.of(shop)).orElseThrow();
  }

  private String id(String name) {
    return item(list(), name).path("id").asText();
  }

  private static JsonNode item(JsonNode response, String name) {
    for (JsonNode item : response.path("items")) {
      if (item.path("name").asText().equals(name)) {
        return item;
      }
    }
    throw new AssertionError(name + " not in " + response.path("items"));
  }

  private static JsonNode recorded(JsonNode usage, String name) {
    return item(usage, name);
  }

  private static String byScope(JsonNode items, String scope) {
    for (JsonNode item : items) {
      if (item.path("scope").asText().equals(scope)) {
        return item.path("id").asText();
      }
    }
    throw new AssertionError(scope);
  }

  private static void skill(Path claude, String name) throws IOException {
    write(claude.resolve("skills/" + name + "/SKILL.md"), "---\ndescription: about " + name + "\n---\nbody");
  }

  private static void agent(Path claude, String name) throws IOException {
    write(claude.resolve("agents/" + name + ".md"), "x");
  }

  private static void write(Path file, String text) throws IOException {
    Files.createDirectories(file.getParent());
    Files.writeString(file, text);
  }
}
