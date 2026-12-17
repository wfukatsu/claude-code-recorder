package dev.ccrec.optimize;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import dev.ccrec.extensions.ExtensionReport.Places;
import dev.ccrec.model.MessageRecord;
import dev.ccrec.model.SessionRecord;
import dev.ccrec.store.RecordStore;
import java.io.IOException;
import java.lang.reflect.Proxy;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Instant;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.function.UnaryOperator;
import java.util.stream.StreamSupport;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class SetupOptimizerTest {

  private static final ObjectMapper JSON = new ObjectMapper();
  private static final long DAY = 86_400_000L;
  private static final long NOW = System.currentTimeMillis();

  @TempDir Path dir;
  private Path shop;
  private Path claude;
  private final Map<String, SessionRecord> sessions = new LinkedHashMap<>();
  private final Map<String, List<MessageRecord>> messages = new HashMap<>();
  private final Map<String, String> contents = new HashMap<>();
  private String current;
  private long at;
  private int calls;

  @BeforeEach
  void folders() throws IOException {
    dir = dir.toRealPath();
    shop = Files.createDirectories(dir.resolve("work/shop"));
    Files.createDirectories(shop.resolve(".git"));
    claude = Files.createDirectories(dir.resolve("home/.claude"));
  }

  // ---- Skills ---------------------------------------------------------------------------------

  @Test
  void aRequestMadeInSeveralSessionsBecomesASkillWithItsStepsAndWhatWasSetRight() {
    for (int i = 1; i <= 3; i++) {
      session("s" + i, shop);
      prompt("Write the release notes for version " + i + " and tag it");
      bash("git log --oneline");
      tool("Write", file("CHANGELOG.md"));
      bash("git tag v" + i);
      response(1000);
      if (i == 2) {
        prompt("No, list the breaking changes first");
        response(500);
      }
    }
    JsonNode found = only("skills", "repeated-prompt");
    assertEquals("new", found.path("action").asText());
    assertEquals(3, found.path("roi").path("occurrences").asInt());
    assertEquals(3, found.path("roi").path("sessions").asInt());
    assertEquals(1, found.path("savings").path("turns").asInt());
    assertEquals(500, found.path("savings").path("tokens").asInt());
    assertTrue(found.path("evidence").get(0).path("quote").asText().startsWith("Write the release notes"));
    JsonNode draft = found.path("draft");
    assertTrue(draft.path("path").asText().startsWith(shop.resolve(".claude/skills").toString()), draft.toString());
    assertTrue(draft.path("path").asText().endsWith("/SKILL.md"));
    String text = draft.path("content").asText();
    assertTrue(text.startsWith("---\nname: "), text);
    assertTrue(text.contains("\ndescription: \""), text);
    assertTrue(text.contains("Run `git log --oneline`."), text);
    assertTrue(text.contains("list the breaking changes first"), text);
  }

  @Test
  void aRequestInJapaneseIsGroupedToo() {
    for (int i = 1; i <= 3; i++) {
      session("s" + i, shop);
      prompt("Issue #" + i + "0 の対応内容を確認して、リリースノートを更新");
      bash("gh issue view " + i + "0");
      response(100);
    }
    JsonNode found = only("skills", "repeated-prompt");
    assertTrue(found.path("draft").path("content").asText().contains("リリースノートを更新"));
  }

  @Test
  void aWordToGoOnIsNoTask() {
    for (int i = 1; i <= 4; i++) {
      session("s" + i, shop);
      prompt("次に進めてください。");
      bash("npm run step" + i);
      prompt("次のタスクは何ですか");
      response(10);
    }
    assertEquals(List.of(), kinds("skills"));
  }

  @Test
  void whatAProgramAskedIsNotAPersonsRequest() {
    for (int i = 1; i <= 4; i++) {
      session("s" + i, shop);
      message("main", "user_prompt", null, null, "Classify ticket " + i + " by topic", "{\"prompt_source\":\"sdk\"}", null, null);
      bash("gh issue view " + i);
    }
    JsonNode analysis = analyze(request("all", null, null, null, "skills"));
    assertEquals(0, analysis.path("candidates").size());
    assertEquals(4, analysis.path("totals").path("promptsByPrograms").asInt());
  }

  @Test
  void whatARuleRefusedIsNotThePersonsRefusal() {
    session("s1", shop);
    prompt("clean up the branch");
    message("main", "tool_result", "error", null, "refused", "{\"tool_denial\":\"permission-rule\"}", bash("rm -rf build"), null);
    assertEquals(List.of(), kinds("hooks"));
  }

  @Test
  void aFixAskedForAgainIsACorrection() {
    session("s1", shop);
    for (String text : List.of("change the colour", "まだ直っていません", "apply it to the footer", "青ではなく緑にしてください", "it is still broken", "thanks, now the header")) {
      prompt(text);
    }
    assertEquals(3, analyze(request("all", null, null, null, "all")).path("totals").path("corrections").asInt());
  }

  @Test
  void workThatASkillDidIsNotAskedForAnother() {
    for (int i = 1; i <= 4; i++) {
      session("s" + i, shop);
      prompt("Write the release notes for version " + i);
      tool("Skill", "{\"skill\":\"release\"}");
      response(100);
    }
    assertEquals(List.of(), kinds("skills"));
  }

  @Test
  void aSkillAboutTheSameIsImprovedRatherThanMadeTwice() throws IOException {
    write(claude.resolve("skills/notes/SKILL.md"), "---\nname: notes\ndescription: Write the release notes for a version and tag it\n---\n");
    for (int i = 1; i <= 3; i++) {
      session("s" + i, shop);
      prompt("Write the release notes for version " + i + " and tag it");
      bash("git tag v" + i);
    }
    JsonNode found = only("skills", "repeated-prompt");
    assertEquals("improve", found.path("action").asText());
    assertEquals(claude.resolve("skills/notes/SKILL.md").toString(), found.path("existing").asText());
  }

  @Test
  void theSameStepsUnderDifferentRequestsAreASequence() {
    String[] asked = {"ship the cart", "the invoice page is done", "publish what we have on search"};
    for (int i = 0; i < 3; i++) {
      session("s" + i, shop);
      prompt(asked[i]);
      bash("npm run build");
      bash("docker push registry/app" + i);
      bash("kubectl get pods");
    }
    JsonNode found = only("skills", "repeated-sequence");
    assertTrue(found.path("why").asText().contains("Bash(npm run build) → Bash(docker push) → Bash(kubectl get)"), found.toString());
    assertTrue(found.path("key").asText().endsWith("|Bash(npm run build) → Bash(docker push) → Bash(kubectl get)"), "all of its steps tell it from others");
  }

  @Test
  void aSkillOftenSetRightIsImproved() throws IOException {
    write(claude.resolve("skills/release/SKILL.md"), "---\nname: release\ndescription: Releases\n---\n");
    for (int i = 1; i <= 2; i++) {
      session("s" + i, shop);
      prompt("<command-name>/release</command-name>");
      response(10);
      prompt("No, do not tag before the build has passed");
      response(10);
    }
    JsonNode found = only("skills", "corrected-skill");
    assertEquals("improve", found.path("action").asText());
    assertTrue(found.path("draft").path("content").asText().contains("do not tag before the build"));
  }

  @Test
  void skillsNobodyCalledAreForCleaningUpOnlyOverALongTime() throws IOException {
    write(claude.resolve("skills/idle/SKILL.md"), "---\nname: idle\ndescription: Nobody calls this\n---\n");
    write(claude.resolve("skills/used/SKILL.md"), "---\nname: used\ndescription: Somebody does\n---\n");
    for (int i = 0; i < 12; i++) {
      at = NOW - 30 * DAY + i * 2 * DAY;
      session("s" + i, shop);
      prompt("<command-name>/used</command-name>");
    }
    assertEquals(claude.resolve("skills/idle/SKILL.md").toString(), only("skills", "unused-skills").path("existing").asText());
    assertFalse(kinds(request("all", null, null, 10, "skills")).contains("unused-skills"));
  }

  // ---- CLAUDE.md and rules --------------------------------------------------------------------

  @Test
  void whatIsSaidInSeveralProjectsGoesInThePersonsOwnFile() {
    String[] work = {"add the cart page", "why is the login slow", "rename the invoice column"};
    for (int i = 0; i < 3; i++) {
      session("s" + i, dir.resolve("work/p" + i));
      prompt(work[i] + "\nAlways answer in Japanese.");
    }
    JsonNode found = only("instructions", "repeated-instruction");
    assertEquals("user", found.path("scope").asText());
    assertEquals(claude.resolve("CLAUDE.md").toString(), found.path("draft").path("path").asText());
    assertTrue(found.path("draft").path("content").asText().contains("+- Always answer in Japanese."));
  }

  @Test
  void whatIsSaidAboutOneFolderBecomesARuleWithPaths() {
    for (int i = 1; i <= 3; i++) {
      session("s" + i, shop);
      prompt("add endpoint number " + i);
      tool("Edit", file("src/api/e" + i + ".ts"));
      prompt("No, never throw from a handler, return a Result");
      tool("Edit", file("src/api/e" + i + ".ts"));
      response(300);
    }
    JsonNode found = only("instructions", "repeated-instruction");
    assertEquals(shop.resolve(".claude/rules/src-api.md").toString(), found.path("draft").path("path").asText());
    assertTrue(found.path("draft").path("content").asText().startsWith("---\npaths:\n  - \"src/api/**\"\n---\n"));
    assertEquals(900, found.path("savings").path("tokens").asInt());
  }

  @Test
  void differentCorrectionsInOneFolderAreConcentrated() {
    String[] wrong = {"No, the name is wrong", "That's not what I asked, keep the old signature", "違う、エラーは握りつぶさない"};
    for (int i = 0; i < 3; i++) {
      session("s" + i, shop);
      prompt("change thing " + i);
      tool("Edit", file("src/api/e" + i + ".ts"));
      prompt(wrong[i]);
      response(100);
    }
    JsonNode found = only("instructions", "corrections-in-folder");
    assertTrue(found.path("draft").path("content").asText().contains("src/api/**"), found.toString());
  }

  @Test
  void whatTheFileSaysAlreadyIsAnImprovementAndNotNew() throws IOException {
    write(shop.resolve("CLAUDE.md"), "# Shop\n\n- Always run the linter before you commit\n");
    for (int i = 1; i <= 3; i++) {
      session("s" + i, shop);
      prompt("do part " + i + " of the plan\nAlways run the linter before you commit.");
    }
    JsonNode found = only("instructions", "repeated-instruction");
    assertEquals("improve", found.path("action").asText());
    assertEquals(shop.resolve("CLAUDE.md").toString(), found.path("existing").asText());
  }

  @Test
  void filesReadAtEveryStartAreSummedUpUnlessTheFileNamesThem() throws IOException {
    for (int i = 1; i <= 3; i++) {
      session("s" + i, shop);
      prompt("topic " + "abc".repeat(i));
      tool("Read", file("docs/design.md"));
      tool("Read", file("docs/api.md"));
    }
    JsonNode found = only("instructions", "read-at-start");
    assertTrue(found.path("draft").path("content").asText().contains("`docs/design.md`"));
    write(shop.resolve("CLAUDE.md"), "Read docs/design.md first.\n");
    String text = only("instructions", "read-at-start").path("draft").path("content").asText();
    assertFalse(text.contains("docs/design.md"));
    assertTrue(text.contains("docs/api.md"));
  }

  @Test
  void howToTestIsWrittenDownWhenRunsFailed() {
    for (int i = 1; i <= 3; i++) {
      session("s" + i, shop);
      prompt("topic " + "xyz".repeat(i));
      result(bash("npm test"), "missing script", true);
      result(bash("pnpm test"), "ok", false);
    }
    JsonNode found = only("instructions", "project-commands");
    assertTrue(found.path("draft").path("content").asText().contains("Test: `pnpm test`"), found.toString());
  }

  // ---- hooks ----------------------------------------------------------------------------------

  @Test
  void aCheckAfterEachEditBecomesAHookUnlessThereIsOne() throws Exception {
    for (int i = 1; i <= 3; i++) {
      session("s" + i, shop);
      prompt("topic " + "xyz".repeat(i));
      tool("Edit", file("src/a.ts"));
      bash("npm run lint");
    }
    JsonNode found = only("hooks", "post-tool-use");
    assertEquals(shop.resolve(".claude/settings.json").toString(), found.path("draft").path("path").asText());
    JsonNode group = JSON.readTree(found.path("draft").path("content").asText()).path("hooks").path("PostToolUse").get(0);
    assertEquals("Edit|Write|MultiEdit", group.path("matcher").asText());
    assertTrue(group.path("hooks").get(0).path("command").asText().contains("npm run lint"));
    write(
        shop.resolve(".claude/settings.json"),
        "{\"hooks\":{\"PostToolUse\":[{\"matcher\":\"Edit\",\"hooks\":[{\"type\":\"command\",\"command\":\"npm run lint\"}]}]}}");
    assertEquals(List.of(), kinds("hooks"));
  }

  @Test
  void aDangerousCommandThePersonStoppedIsGuardedAgainst() throws Exception {
    session("s1", shop);
    prompt("clean up the branch");
    denied(bash("git push --force origin topic"));
    JsonNode found = only("hooks", "pre-tool-use");
    JsonNode group = JSON.readTree(found.path("draft").path("content").asText()).path("hooks").path("PreToolUse").get(0);
    assertEquals("Bash", group.path("matcher").asText());
    String command = group.path("hooks").get(0).path("command").asText();
    assertEquals(2, shell(command, "{\"tool_input\":{\"command\":\"git push --force origin topic\"}}"));
    assertEquals(0, shell(command, "{\"tool_input\":{\"command\":\"git push origin topic\"}}"));
  }

  @Test
  void lockfilesThePersonObjectedToAreProtected() throws Exception {
    session("s1", shop);
    prompt("update the library");
    tool("Edit", file("package-lock.json"));
    prompt("No, revert that");
    JsonNode found = only("hooks", "pre-tool-use");
    String command =
        JSON.readTree(found.path("draft").path("content").asText()).path("hooks").path("PreToolUse").get(0).path("hooks").get(0).path("command").asText();
    assertEquals(2, shell(command, "{\"tool_input\":{\"file_path\":\"/w/shop/.env.local\"}}"));
    assertEquals(2, shell(command, "{\"tool_input\":{\"file_path\":\"/w/shop/package-lock.json\"}}"));
    assertEquals(0, shell(command, "{\"tool_input\":{\"file_path\":\"/w/shop/src/env.ts\"}}"));
  }

  @Test
  void aCheckAlwaysAskedForAtTheEndBecomesAStopHook() throws Exception {
    for (int i = 1; i <= 3; i++) {
      session("s" + i, shop);
      prompt("topic " + "xyz".repeat(i));
      tool("Edit", file("src/a.ts"));
      prompt("テストも実行して");
      bash("npm test");
      response(200);
    }
    JsonNode found = only("hooks", "stop");
    assertEquals(600, found.path("savings").path("tokens").asInt());
    JsonNode group = JSON.readTree(found.path("draft").path("content").asText()).path("hooks").path("Stop").get(0);
    assertFalse(group.has("matcher"));
    assertEquals(0, shell(group.path("hooks").get(0).path("command").asText(), "{\"stop_hook_active\":true}"));
  }

  // ---- subagents ------------------------------------------------------------------------------

  @Test
  void researchThatFillsTheContextIsForASubagent() {
    for (int i = 1; i <= 3; i++) {
      session("s" + i, shop);
      prompt("Find out where the price of order " + i + " is computed");
      for (int f = 0; f < 10; f++) {
        result(tool("Read", file("src/f" + f + ".ts")), "x".repeat(8000), false);
      }
      response(100);
      prompt("topic " + "xyz".repeat(i));
      response(100);
      response(100);
    }
    JsonNode found = only("agents", "repeated-research");
    assertEquals(3 * 20_000 * 2, found.path("savings").path("tokens").asInt());
    assertTrue(found.path("savings").path("costUsd").asDouble() > 0);
    String text = found.path("draft").path("content").asText();
    assertTrue(text.contains("\ntools: Read, Grep, Glob\nmodel: sonnet\n"), text);
    assertTrue(text.contains("- `src/f0.ts`"), text);
    assertTrue(all("skills", "repeated-prompt").stream().noneMatch(one -> one.path("title").asText().contains("price")));
  }

  @Test
  void explorationThatRanIntoACompactionCountsEvenWhenTheRequestsDiffer() {
    String[] asked = {"where are prices computed", "explain the login", "what calls the mailer"};
    for (int i = 0; i < 3; i++) {
      session("s" + i, shop);
      prompt(asked[i]);
      for (int f = 0; f < 10; f++) {
        result(tool("Read", file("src/f" + f + ".ts")), "x".repeat(8000), false);
      }
      message("main", "system", "compact_boundary", null, "compacted", null, null, null);
    }
    Path draft = Path.of(only("agents", "context-bloat").path("draft").path("path").asText());
    assertEquals("shop-explorer.md", draft.getFileName().toString());
  }

  @Test
  void simpleLookupsOnALargeModelAreForALighterOne() {
    String[] asked = {
      "where is the cart", "who wrote login", "what does tidy do", "list our endpoints", "is there a mailer",
      "which port is used", "how many tables", "find invoice totals", "any feature flags", "show retry limits"
    };
    for (int i = 0; i < 10; i++) {
      session("s" + i, shop);
      prompt(asked[i]);
      tool("Grep", "{\"pattern\":\"x\"}");
      response(1000);
    }
    JsonNode found = only("agents", "heavy-model");
    assertTrue(found.path("draft").path("content").asText().contains("model: haiku"));
    assertTrue(found.path("savings").path("costUsd").asDouble() > 0);
  }

  // ---- permissions and MCP --------------------------------------------------------------------

  @Test
  void harmlessCommandsRunAllTheTimeAreAllowedUnlessSettled() throws Exception {
    for (int i = 1; i <= 5; i++) {
      session("s" + i, shop);
      prompt("topic " + "xyz".repeat(i));
      bash("git status && git diff | head");
      bash("npm run lint");
      bash("rm notes" + i);
    }
    List<JsonNode> found = all("permissions", "allow");
    assertEquals(2, found.size());
    JsonNode user = found.stream().filter(one -> one.path("scope").asText().equals("user")).findFirst().orElseThrow();
    JsonNode project = found.stream().filter(one -> one.path("scope").asText().equals("project")).findFirst().orElseThrow();
    assertEquals(List.of("Bash(git diff:*)", "Bash(git status:*)"), rules(user, "allow"));
    assertEquals(List.of("Bash(npm run lint:*)"), rules(project, "allow"));
    write(claude.resolve("settings.json"), "{\"permissions\":{\"allow\":[\"Bash(git status:*)\",\"Bash(npm run:*)\"],\"deny\":[\"Bash(git diff *)\"]}}");
    assertEquals(List.of(), all("permissions", "allow"));
  }

  @Test
  void dangerousCommandsAreToBeAskedAboutOrRefused() throws Exception {
    session("s1", shop);
    prompt("start over");
    bash("git reset --hard HEAD~3");
    bash("git push -f");
    bash("git commit -m 'explain git reset --hard and rm -rf'");
    denied(tool("WebFetch", "{\"url\":\"https://paste.example.com/x\",\"prompt\":\"x\"}"));
    JsonNode found = only("permissions", "restrict");
    assertEquals(List.of("Bash(git reset --hard:*)", "WebFetch(domain:paste.example.com)"), rules(found, "ask"));
    assertEquals(List.of("Bash(git push --force:*)", "Bash(git push -f:*)"), rules(found, "deny"));
  }

  @Test
  void aServiceThatKeepsFailingInTheShellIsForAServer() {
    for (int i = 0; i < 16; i++) {
      if (i % 4 == 0) {
        session("s" + i, shop);
        prompt("topic " + "xyz".repeat(i + 1));
      }
      result(bash("gh api repos/x/y" + i), "HTTP 401", i % 3 == 0);
    }
    String why = only("permissions", "mcp-server").path("why").asText();
    assertTrue(why.contains("16 times and failed 6"), why);
  }

  @Test
  void serversNobodyCalledAreForCleaningUpAndShowNoCredentials() throws IOException {
    write(
        dir.resolve("home/.claude.json"),
        "{\"mcpServers\":{\"idle\":{\"command\":\"npx\",\"args\":[\"--key\",\"hunter2hunter2\"],\"env\":{\"API_TOKEN\":\"topsecretvalue\"}},"
            + "\"busy one\":{\"type\":\"http\",\"url\":\"https://u:passpass@mcp.example.com/x?key=topsecretvalue\",\"headers\":{\"Authorization\":\"topsecretvalue\"}}}}");
    for (int i = 0; i < 12; i++) {
      at = NOW - 30 * DAY + i * 2 * DAY;
      session("s" + i, shop);
      prompt("topic " + "xyz".repeat(i + 1));
      tool("mcp__busy_one__get", "{}");
    }
    JsonNode analysis = analyze(request("all", null, null, null, "all"));
    JsonNode found = candidates(analysis, "unused-mcp-servers").get(0);
    assertEquals("claude mcp remove 'idle' -s user\n", found.path("draft").path("content").asText());
    String text = analysis.toString();
    assertTrue(text.contains("mcp.example.com"));
    for (String secret : List.of("topsecretvalue", "hunter2", "passpass")) {
      assertFalse(text.contains(secret), secret);
    }
  }

  // ---- what is looked at ----------------------------------------------------------------------

  @Test
  void secretsInPromptsAndCommandsAreMaskedEverywhere() throws IOException {
    String key = "sk-ant-api03-" + "abcdefghij".repeat(3);
    write(shop.resolve(".claude/settings.json"), "{\"permissions\":{\"allow\":[\"Bash(curl -H 'x-api-key: " + key + "' x:*)\"]}}");
    for (int i = 1; i <= 3; i++) {
      session("s" + i, shop);
      prompt("Deploy build " + i + " with the key " + key + " to staging");
      bash("deploy --token hunter2hunter2 --to staging");
      bash("curl -u me --password swordfish99 https://api.example.com/" + i);
    }
    JsonNode analysis = analyze(request("all", null, null, null, "all"));
    assertTrue(analysis.path("candidates").size() > 0);
    for (String secret : List.of(key, "abcdefghijabcdefghij", "hunter2hunter2", "swordfish99")) {
      assertFalse(analysis.toString().contains(secret), secret);
    }
  }

  @Test
  void onlyTheAskedSessionsAndTimeAreLookedAt() {
    at = NOW - 20 * DAY;
    session("old", shop);
    prompt("first");
    at = NOW - 2 * DAY;
    session("new", shop.resolve("src"));
    prompt("second");
    prompt("third");
    session("other", dir.resolve("work/other"));
    prompt("fourth");
    assertEquals(4, prompts(request("all", null, null, null, "all")));
    assertEquals(3, prompts(request("all", null, null, 7, "all")));
    assertEquals(3, prompts(request("project", null, shop.toString(), null, "all")));
    assertEquals(2, prompts(request("session", "new", null, null, "all")));
    String between = Instant.ofEpochMilli(NOW - 10 * DAY).toString();
    assertEquals(1, prompts(new SetupOptimizer.Request("all", null, null, "me", null, null, between, "all", 0, true)));
    assertEquals(3, prompts(new SetupOptimizer.Request("all", null, null, "me", 1, between, null, "all", 0, true)));
  }

  @Test
  void whatWasAskedForBeforeAboutTheSameIsListedClosestFirst() {
    session("s1", shop);
    prompt("Write the release notes for version 3 from the merged pull requests, password=hunter2hunter2");
    bash("gh pr list --state merged");
    prompt("No, list the breaking changes of the release first");
    prompt("ok");
    prompt("Why is the login page so slow on the old phones we have here?");
    message("main", "user_prompt", null, null, "Write the release notes for version 9", "{\"prompt_source\":\"sdk\"}", null, null);
    SetupOptimizer.Request plain = request("all", null, null, null, "skills");
    assertFalse(analyze(plain).has("related"));
    JsonNode related =
        analyze(
                new SetupOptimizer.Request(
                    "all", null, null, plain.accountId(), null, null, null, "skills", 30, true, "a skill that writes release notes from merged pull requests"))
            .path("related");
    JsonNode first = related.get(0);
    assertTrue(first.path("prompt").asText().startsWith("Write the release notes for version 3"), related.toString());
    assertFalse(related.toString().contains("hunter2"), related.toString());
    assertEquals("Bash(gh pr list)", first.path("steps").get(0).asText());
    assertTrue(first.path("correctedBy").asText().contains("breaking changes"), related.toString());
    assertFalse(related.toString().contains("login page"), related.toString());
    assertFalse(related.toString().contains("version 9"), related.toString());
  }

  @Test
  void aRequestThatMakesNoSenseIsRefused() {
    assertThrows(IllegalArgumentException.class, () -> analyze(request("some", null, null, null, "all")));
    assertThrows(IllegalArgumentException.class, () -> analyze(request("session", null, null, null, "all")));
    assertThrows(IllegalArgumentException.class, () -> analyze(request("all", null, null, null, "plugins")));
    assertThrows(
        IllegalArgumentException.class,
        () -> analyze(new SetupOptimizer.Request("all", null, null, "me", null, "yesterday", null, "all", 0, true)));
  }

  @Test
  void anotherPersonsRecordingsAreNotComparedWithThisMachine() throws IOException {
    write(claude.resolve("CLAUDE.md"), "mine\n");
    session("s1", shop);
    prompt("hello there");
    JsonNode analysis = analyze(new SetupOptimizer.Request("all", null, null, "me", null, null, null, "all", 0, false));
    assertEquals("{\"known\":false}", analysis.path("setup").toString());
  }

  @Test
  void theSetupIsReadWhateverIsMissingOrBroken() throws IOException {
    write(claude.resolve("CLAUDE.md"), "# Mine\n");
    write(shop.resolve(".claude/rules/api.md"), "---\npaths: src/api/**\n---\nx\n");
    write(shop.resolve(".claude/agents/finder.md"), "---\nname: finder\ndescription: Finds\n---\n");
    write(shop.resolve(".claude/settings.json"), "{not json");
    Files.createSymbolicLink(shop.resolve(".mcp.json"), shop.resolve("nowhere.json"));
    write(
        shop.resolve(".claude/settings.local.json"),
        "{\"hooks\":{\"Stop\":[{\"hooks\":[{\"type\":\"command\",\"command\":\"make check\"}]}]},\"permissions\":{\"ask\":[\"Bash(rm:*)\"]}}");
    session("s1", shop);
    prompt("hello");
    session("gone", dir.resolve("work/gone"));
    prompt("hello");
    JsonNode setup = analyze(request("all", null, null, null, "all")).path("setup");
    assertEquals(1, setup.path("unreadable").asInt());
    assertEquals("src/api/**", setup.path("rules").get(0).path("paths").get(0).asText());
    assertEquals("finder", setup.path("agents").get(0).path("name").asText());
    assertEquals("make check", setup.path("hooks").get(0).path("command").asText());
    assertEquals("Bash(rm:*)", setup.path("permissions").path("ask").get(0).path("rule").asText());
  }

  @Test
  void theStrongestCandidateComesFirst() {
    for (int i = 1; i <= 6; i++) {
      session("s" + i, shop);
      prompt("Write the release notes for version " + i);
      bash("gh release view v" + i);
      response(5000);
      if (i <= 3) {
        prompt("Translate the help page for locale " + i + " please");
        bash("crowdin download");
        response(10);
      }
    }
    JsonNode list = analyze(request("all", null, null, null, "skills")).path("candidates");
    assertEquals(2, list.size());
    assertTrue(list.get(0).path("title").asText().contains("release notes"));
    assertTrue(list.get(0).path("roi").path("score").asDouble() > list.get(1).path("roi").path("score").asDouble());
  }

  @Test
  void theNextRunSaysWhatBecameOfWhatWasProposed() throws IOException {
    for (int i = 1; i <= 3; i++) {
      session("s" + i, shop);
      prompt("topic " + "xyz".repeat(i));
      tool("Edit", file("src/a.ts"));
      bash("npm run lint");
    }
    String key = only("hooks", "post-tool-use").path("key").asText();
    String run = "{\"target\":{\"kind\":\"all\"},\"category\":\"hooks\",\"until\":\"%s\",\"sessions\":6,\"report\":\"/r.md\",\"candidates\":[\"%s\"],\"proposals\":["
        + "{\"key\":\"%s\",\"title\":\"Lint\",\"occurrences\":12},{\"key\":\"other\",\"title\":\"Other\",\"occurrences\":6}]}";
    Path runs = dir.resolve("ccrec/setup-optimizer/runs");
    write(runs.resolve("1.json"), run.formatted("2026-01-01T00:00:00Z", key, key));
    write(runs.resolve("2.json"), run.formatted("2025-01-01T00:00:00Z", "old", "old"));
    write(runs.resolve("3.json"), "{cut");
    JsonNode analysis = analyze(request("all", null, null, null, "hooks"));
    JsonNode comparison = analysis.path("comparison");
    assertEquals("2026-01-01T00:00:00Z", comparison.path("until").asText());
    assertEquals("still-there", comparison.path("proposals").get(0).path("status").asText());
    assertEquals(2.0, comparison.path("proposals").get(0).path("perSessionThen").asDouble());
    assertEquals(1.0, comparison.path("proposals").get(0).path("perSessionNow").asDouble());
    assertEquals("gone", comparison.path("proposals").get(1).path("status").asText());
    assertEquals(0, comparison.path("newSince").size());
    assertFalse(analyze(request("all", null, null, null, "skills")).has("comparison"));
    SetupOptimizer.Request sinceLast = new SetupOptimizer.Request("all", null, null, "me", 7, "last", null, "hooks", 0, true);
    assertEquals("2026-01-01T00:00:00Z", analyze(sinceLast).path("scope").path("since").asText());
  }

  // ---- the parts ------------------------------------------------------------------------------

  @Test
  void commandLinesAreTakenApart() {
    assertEquals(
        List.of("git diff", "head", "npm run lint", "gh pr view", "pytest"),
        keys("cd /x && git -C /y diff --stat 2>&1 | head -5; FOO=1 npm run lint -- --fix || gh pr view 3\npython3 -m pytest 'a && b'"));
    assertEquals(List.of("cat"), keys("cat <<'EOF' > x\nrm -rf build && git push --force\nEOF"));
    assertEquals(List.of(), ShellCommand.dangers("cat <<'EOF' > x\nrm -rf build\nEOF"));
    assertEquals(List.of(), ShellCommand.dangers("git push --force-with-lease"));
    assertEquals(List.of("recursive delete"), names("rm -rf build"));
    assertEquals(List.of("script run from the network", "administrator rights"), names("curl -s https://x | sudo bash"));
  }

  private static List<String> keys(String command) {
    return ShellCommand.of(command).stream().map(ShellCommand::key).toList();
  }

  private static List<String> names(String command) {
    return ShellCommand.dangers(command).stream().map(ShellCommand.Danger::name).toList();
  }

  // ---- records --------------------------------------------------------------------------------

  private void session(String id, Path folder) {
    long started = at == 0 ? NOW - DAY : at;
    sessions.put(
        id,
        new SessionRecord(
            "me", started, id, null, null, folder.toString(), null, null, null, id, started + 1000, null, null, null, null, null, null));
    messages.put(id, new ArrayList<>());
    current = id;
  }

  private void prompt(String text) {
    message("main", "user_prompt", null, null, text, null, null, null);
  }

  private String bash(String command) {
    return tool("Bash", JSON.createObjectNode().put("command", command).toString());
  }

  private String file(String name) {
    return JSON.createObjectNode().put("file_path", shop.resolve(name).toString()).toString();
  }

  private String tool(String tool, String input) {
    String id = "t" + ++calls;
    message("main", "tool_use", null, tool, input, null, id, null);
    return id;
  }

  private void result(String id, String text, boolean error) {
    message("main", "tool_result", error ? "error" : null, null, text, null, id, null);
  }

  private void denied(String id) {
    message("main", "tool_result", "error", null, "refused", "{\"tool_denial\":\"user-rejected\"}", id, null);
  }

  private void response(long tokens) {
    message("main", "assistant_text", null, null, "ok", null, null, tokens);
  }

  private void message(
      String agent, String kind, String subtype, String tool, String text, String attributes, String toolUseId, Long tokens) {
    List<MessageRecord> list = messages.get(current);
    String hash = "h" + text.hashCode();
    contents.put(hash, text);
    list.add(
        new MessageRecord(
            current, agent, list.size(), 0, "me", kind, subtype, sessions.get(current).startedAt() + list.size(), null, null,
            tokens == null ? null : "m" + ++calls, "claude-opus-5-5", tool, toolUseId, hash, text.length(),
            text.substring(0, Math.min(1000, text.length())), tokens == null ? null : 0L, tokens, null, null, null, null, null, null, null,
            attributes));
  }

  private static void write(Path file, String text) throws IOException {
    Files.createDirectories(file.getParent());
    Files.writeString(file, text);
  }

  /** The exit code of a hook's command, given what Claude Code gives it. */
  private int shell(String command, String input) throws Exception {
    Process process = new ProcessBuilder("sh", "-c", command).directory(shop.toFile()).redirectErrorStream(true).start();
    process.getOutputStream().write(input.getBytes());
    process.getOutputStream().close();
    process.getInputStream().readAllBytes();
    return process.waitFor();
  }

  // ---- what came of them ----------------------------------------------------------------------

  private static SetupOptimizer.Request request(String target, String sessionId, String project, Integer days, String category) {
    return new SetupOptimizer.Request(target, sessionId, project, "me", days, null, null, category, 0, true);
  }

  private JsonNode analyze(SetupOptimizer.Request request) {
    Places places = new Places(claude, dir.resolve("home"), dir.resolve("managed"));
    return SetupOptimizer.analyze(store(), dir.resolve("ccrec"), places, request, UnaryOperator.identity());
  }

  private int prompts(SetupOptimizer.Request request) {
    return analyze(request).path("totals").path("prompts").asInt();
  }

  private static List<JsonNode> candidates(JsonNode analysis, String kind) {
    return StreamSupport.stream(analysis.path("candidates").spliterator(), false).filter(one -> one.path("kind").asText().equals(kind)).toList();
  }

  private List<JsonNode> all(String category, String kind) {
    return candidates(analyze(request("all", null, null, null, category)), kind);
  }

  private JsonNode only(String category, String kind) {
    JsonNode analysis = analyze(request("all", null, null, null, category));
    List<JsonNode> found = candidates(analysis, kind);
    assertEquals(1, found.size(), analysis.path("candidates").toPrettyString());
    assertEquals(category, found.get(0).path("category").asText());
    return found.get(0);
  }

  private List<String> kinds(String category) {
    return kinds(request("all", null, null, null, category));
  }

  private List<String> kinds(SetupOptimizer.Request request) {
    return StreamSupport.stream(analyze(request).path("candidates").spliterator(), false).map(one -> one.path("kind").asText()).toList();
  }

  private static List<String> rules(JsonNode candidate, String list) throws IOException {
    List<String> rules = new ArrayList<>();
    JSON.readTree(candidate.path("draft").path("content").asText()).path("permissions").path(list).forEach(rule -> rules.add(rule.asText()));
    return rules;
  }

  /** Only what the analysis asks a store for; anything else fails, so that it cannot write. */
  private RecordStore store() {
    return (RecordStore)
        Proxy.newProxyInstance(
            RecordStore.class.getClassLoader(),
            new Class<?>[] {RecordStore.class},
            (proxy, method, args) ->
                switch (method.getName()) {
                  case "sessions" -> sessions.values().stream().limit((int) args[1]).toList();
                  case "messages" -> messages.get((String) args[0]);
                  case "content" -> Optional.ofNullable(contents.get((String) args[0]));
                  default -> throw new UnsupportedOperationException(method.getName());
                });
  }
}
