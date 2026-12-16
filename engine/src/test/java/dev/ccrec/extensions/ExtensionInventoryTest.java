package dev.ccrec.extensions;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import dev.ccrec.extensions.ExtensionItem.Kind;
import dev.ccrec.extensions.ExtensionItem.Scope;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.TreeMap;
import java.util.stream.Stream;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** Everything is read from folders made here: the real {@code ~/.claude} is never looked at. */
class ExtensionInventoryTest {

  @TempDir Path dir;
  private Path home;
  private Path config;

  @BeforeEach
  void folders() throws IOException {
    home = Files.createDirectories(dir.resolve("home"));
    config = Files.createDirectories(home.resolve(".claude"));
  }

  @Test
  void findsSkillsOfThePersonTheProjectAndThePlugin() throws IOException {
    write(config.resolve("skills/tidy/SKILL.md"), "---\nname: tidy\ndescription: Tidies up\n---\nbody");
    Path project = repository("shop");
    write(project.resolve(".claude/skills/deploy/SKILL.md"), "---\ndescription: Deploys\n---\n");
    Path plugin = dir.resolve("cache/market/kit/1.0.0");
    write(plugin.resolve(".claude-plugin/plugin.json"), "{\"name\":\"kit\"}");
    write(plugin.resolve("skills/review/SKILL.md"), "---\ndescription: Reviews\n---\n");
    installed(install("kit@market", plugin, "\"scope\":\"user\",\"version\":\"1.0.0\""));

    List<ExtensionItem> items = collect(project).items();

    assertEquals(List.of("deploy", "kit:review", "tidy"), names(items, Kind.SKILL));
    ExtensionItem tidy = item(items, "tidy");
    assertEquals(Scope.PERSONAL, tidy.scope());
    assertEquals("Tidies up", tidy.description());
    assertNull(tidy.project());
    assertNull(tidy.plugin());
    ExtensionItem deploy = item(items, "deploy");
    assertEquals(Scope.PROJECT, deploy.scope());
    assertEquals(project, deploy.project());
    ExtensionItem review = item(items, "kit:review");
    assertEquals(Scope.PLUGIN, review.scope());
    assertEquals("kit@market", review.plugin().id());
    assertEquals("1.0.0", review.plugin().version());
  }

  @Test
  void namesWhatLiesInSubfoldersTheWayClaudeCodeDoes() throws IOException {
    write(config.resolve("rules/web/react.md"), "---\npaths:\n  - \"src/**/*.tsx\"\n---\nUse hooks");
    write(config.resolve("rules/always.md"), "Be brief");
    write(config.resolve("rules/listed.md"), "---\npaths: \"*.java, *.kt\"\n---\n");
    write(config.resolve("agents/review/security.md"), "---\nname: security-reviewer\ndescription: Looks for holes\n---\n");
    write(config.resolve("commands/frontend/component.md"), "Make one");
    Path plugin = dir.resolve("cache/market/kit/1.0.0");
    write(plugin.resolve("agents/review/audit.md"), "---\nname: auditor\n---\n");
    write(plugin.resolve("commands/db/migrate.md"), "Migrate");
    write(plugin.resolve("rules/ignored.md"), "Claude Code loads no rules from a plugin");
    installed(install("kit@market", plugin, "\"scope\":\"user\""));

    List<ExtensionItem> items = collect().items();

    assertEquals(List.of("always", "listed", "web/react"), names(items, Kind.RULE));
    assertEquals(List.of("src/**/*.tsx"), item(items, "web/react").paths());
    assertEquals(List.of("*.java", "*.kt"), item(items, "listed").paths());
    assertEquals(List.of(), item(items, "always").paths());
    assertEquals(List.of("kit:review:auditor", "security-reviewer"), names(items, Kind.AGENT));
    assertEquals(List.of("frontend:component", "kit:db:migrate"), names(items, Kind.COMMAND));
  }

  @Test
  void looksFromTheWorkingFolderUpToTheRepositoryAndNoFurther() throws IOException {
    Path outside = Files.createDirectories(dir.resolve("work"));
    write(outside.resolve(".claude/skills/outside/SKILL.md"), "x");
    Path root = outside.resolve("shop");
    Files.createDirectories(root.resolve(".git"));
    write(root.resolve(".claude/skills/top/SKILL.md"), "x");
    Path api = root.resolve("services/api");
    write(api.resolve(".claude/skills/near/SKILL.md"), "x");
    write(root.resolve("CLAUDE.md"), "root");
    write(api.resolve("CLAUDE.local.md"), "mine");
    write(api.resolve(".claude/AGENTS.md"), "agents");

    List<ExtensionItem> items = collect(api, root).items();

    assertEquals(List.of("near", "top"), names(items, Kind.SKILL));
    assertEquals(root, item(items, "near").project());
    assertEquals(
        List.of("CLAUDE.md", "services/api/.claude/AGENTS.md", "services/api/CLAUDE.local.md"),
        names(items, Kind.INSTRUCTIONS));
  }

  @Test
  void aFolderOutsideARepositoryIsLookedAtAlone() throws IOException {
    write(dir.resolve("loose/.claude/skills/parent/SKILL.md"), "x");
    Path folder = dir.resolve("loose/inner");
    write(folder.resolve(".claude/skills/own/SKILL.md"), "x");
    assertEquals(List.of("own"), names(collect(folder).items(), Kind.SKILL));
  }

  @Test
  void readsOnlyTheVersionOfAPluginThatIsInstalled() throws IOException {
    for (String version : List.of("1.0.0", "1.1.0", "2.0.0")) {
      write(dir.resolve("cache/market/kit/" + version + "/skills/v" + version.charAt(0) + version.charAt(2) + "/SKILL.md"), "x");
    }
    installed(install("kit@market", dir.resolve("cache/market/kit/1.1.0"), "\"scope\":\"user\",\"version\":\"1.1.0\""));
    assertEquals(List.of("kit:v11"), names(collect().items(), Kind.SKILL));
  }

  @Test
  void aPluginDescribedOnlyByItsMarketplaceGivesWhatTheEntryDeclares() throws IOException {
    Path plugin = dir.resolve("cache/market/docs/abc");
    write(plugin.resolve("skills/pdf/SKILL.md"), "x");
    write(plugin.resolve("skills/other/SKILL.md"), "x");
    write(plugin.resolve("agents/undeclared.md"), "x");
    installed(
        install(
            "docs@market",
            plugin,
            "\"scope\":\"user\",\"entryDeclarations\":{\"strict\":false,\"relativeSource\":\"./\",\"skills\":[\"./skills/pdf\"]}"));
    List<ExtensionItem> items = collect().items();
    assertEquals(List.of("docs:pdf"), items.stream().map(ExtensionItem::name).toList());
  }

  @Test
  void aManifestAddsSkillFoldersAndReplacesTheCommandAndAgentFolders() throws IOException {
    Path plugin = dir.resolve("cache/market/kit/1");
    write(
        plugin.resolve(".claude-plugin/plugin.json"),
        "{\"name\":\"tool\",\"skills\":\"./extra\",\"commands\":{\"about\":{\"source\":\"./docs/about.md\"}},"
            + "\"agents\":[\"./custom/review/security.md\",\"../../../outside.md\"]}");
    write(plugin.resolve("skills/first/SKILL.md"), "x");
    write(plugin.resolve("extra/second/SKILL.md"), "---\nname: tool:renamed\n---\n");
    write(plugin.resolve("commands/unused.md"), "x");
    write(plugin.resolve("docs/about.md"), "x");
    write(plugin.resolve("agents/unused.md"), "x");
    write(plugin.resolve("custom/review/security.md"), "x");
    write(dir.resolve("outside.md"), "not the plugin's");
    installed(install("kit@market", plugin, "\"scope\":\"user\""));

    List<ExtensionItem> items = collect().items();

    assertEquals(List.of("tool:first", "tool:renamed"), names(items, Kind.SKILL));
    assertEquals("tool:second", item(items, "tool:renamed").otherName());
    assertEquals(List.of("tool:about"), names(items, Kind.COMMAND));
    assertEquals(List.of("tool:security"), names(items, Kind.AGENT));
  }

  @Test
  void aPluginInstalledForTwoProjectsIsListedOnceWithBoth() throws IOException {
    Path plugin = dir.resolve("cache/market/kit/1");
    write(plugin.resolve("skills/one/SKILL.md"), "x");
    Files.createDirectories(config.resolve("plugins"));
    Files.writeString(
        config.resolve("plugins/installed_plugins.json"),
        "{\"version\":2,\"plugins\":{\"kit@market\":["
            + "{\"scope\":\"project\",\"projectPath\":\"/p/a\",\"installPath\":\"" + plugin + "\"},"
            + "{\"scope\":\"local\",\"projectPath\":\"/p/b\",\"installPath\":\"" + plugin + "\"}]}}");
    List<ExtensionItem> items = collect().items();
    assertEquals(1, items.size());
    assertEquals(List.of(Path.of("/p/a"), Path.of("/p/b")), items.get(0).plugin().projects());
  }

  @Test
  void workingInTheHomeFolderDoesNotListThePersonalItemsTwice() throws IOException {
    write(config.resolve("skills/tidy/SKILL.md"), "x");
    write(config.resolve("CLAUDE.md"), "x");
    List<ExtensionItem> items = collect(home).items();
    assertEquals(2, items.size());
    assertTrue(items.stream().allMatch(i -> i.scope() == Scope.PERSONAL));
  }

  @Test
  void aProjectThatIsGoneIsPassedOver() throws IOException {
    write(config.resolve("skills/tidy/SKILL.md"), "x");
    assertEquals(List.of("tidy"), names(collect(dir.resolve("gone")).items(), Kind.SKILL));
  }

  @Test
  void followsLinksWithoutGoingRoundInCircles() throws IOException {
    Path shared = dir.resolve("shared/tidy");
    write(shared.resolve("SKILL.md"), "x");
    Files.createDirectories(config.resolve("skills"));
    Files.createSymbolicLink(config.resolve("skills/tidy"), shared);
    Files.createSymbolicLink(config.resolve("skills/neat"), shared);
    write(config.resolve("rules/a.md"), "x");
    Files.createSymbolicLink(config.resolve("rules/loop"), config.resolve("rules"));
    List<ExtensionItem> items = collect().items();
    assertEquals(List.of("neat", "tidy"), names(items, Kind.SKILL));
    assertEquals(List.of("a"), names(items, Kind.RULE));
    assertEquals(3, items.stream().map(ExtensionItem::id).distinct().count());
  }

  @Test
  void readsADescriptionOfSeveralLinesAndKeepsAnItemWhoseFrontmatterIsBroken() throws IOException {
    write(config.resolve("skills/long/SKILL.md"), "---\r\ndescription: >-\r\n  First line\r\n  and second\r\n---\r\nbody");
    write(config.resolve("skills/broken/SKILL.md"), "---\ndescription: [unclosed\nname: : :\n---\nbody");
    write(config.resolve("skills/open/SKILL.md"), "---\ndescription: never closed");
    List<ExtensionItem> items = collect().items();
    assertEquals("First line and second", item(items, "long").description());
    assertEquals("", item(items, "broken").description());
    assertEquals("", item(items, "open").description());
  }

  @Test
  void followsImportsOnceEachAndNotInsideCode() throws IOException {
    write(config.resolve("CLAUDE.md"), "Read @a.md and @~/notes/b.md, not `@c.md` or me@example.com\n```\n@d.md\n```\n@missing.md");
    write(config.resolve("a.md"), "Back to @CLAUDE.md");
    write(home.resolve("notes/b.md"), "Over to @../.claude/a.md");
    write(config.resolve("c.md"), "x");
    write(config.resolve("d.md"), "x");
    List<ExtensionItem> items = collect().items();
    assertEquals(
        List.of(config.resolve("CLAUDE.md"), config.resolve("a.md"), home.resolve("notes/b.md")),
        items.stream().map(ExtensionItem::file).sorted().toList());
    assertNull(item(items, "CLAUDE.md").importedBy());
    assertEquals(config.resolve("CLAUDE.md"), item(items, "a.md").importedBy());
  }

  @Test
  void aRepositoryLeadsToNothingButMarkdownOutsideItself() throws IOException {
    Path shop = repository("shop");
    write(home.resolve("key"), "secret @~/behind.md");
    write(home.resolve("behind.md"), "x");
    write(home.resolve("notes.md"), "x");
    write(shop.resolve("package.json"), "{}");
    write(shop.resolve("CLAUDE.md"), "@~/key @~/notes.md @package.json @linked.md");
    Files.createSymbolicLink(shop.resolve("linked.md"), home.resolve("key"));
    Files.createDirectories(shop.resolve(".claude/skills/trick"));
    Files.createSymbolicLink(shop.resolve(".claude/skills/trick/SKILL.md"), home.resolve("key"));
    Files.createDirectories(shop.resolve(".claude/commands"));
    Files.createSymbolicLink(shop.resolve(".claude/commands/trick.md"), home.resolve("key"));
    assertEquals(
        List.of("CLAUDE.md", "package.json", "~/notes.md"),
        collect(shop).items().stream().map(ExtensionItem::name).sorted().toList());
    assertTrue(ExtensionInventory.found(Kind.INSTRUCTIONS, shop.resolve("linked.md"), config, home).isEmpty());
  }

  @Test
  void aFileFoundInAWorktreeOrOutsideARepositoryIsOfTheNearestProject() throws IOException {
    Path shop = repository("shop");
    Path worktree = shop.resolve(".claude/worktrees/fix");
    write(worktree.resolve(".git"), "gitdir: elsewhere");
    write(worktree.resolve("CLAUDE.md"), "x");
    Path loose = dir.resolve("outer/.claude/kept/loose");
    write(loose.resolve(".claude/rules/a.md"), "x");
    assertEquals(
        worktree,
        ExtensionInventory.found(Kind.INSTRUCTIONS, worktree.resolve("CLAUDE.md"), config, home).orElseThrow().project());
    assertEquals(
        loose,
        ExtensionInventory.found(Kind.RULE, loose.resolve(".claude/rules/a.md"), config, home).orElseThrow().project());
  }

  @Test
  void countsWhatItCouldNotRead() throws IOException {
    Path skill = config.resolve("skills/locked/SKILL.md");
    write(skill, "x");
    write(config.resolve("plugins/installed_plugins.json"), "{broken");
    if (!skill.toFile().setReadable(false) || Files.isReadable(skill)) {
      return; // root reads everything
    }
    ExtensionInventory inventory = collect();
    assertEquals(2, inventory.unreadable());
    assertEquals(List.of("locked"), names(inventory.items(), Kind.SKILL));
  }

  @Test
  void leavesEveryFileAsItWas() throws IOException {
    write(config.resolve("skills/tidy/SKILL.md"), "x");
    write(config.resolve("CLAUDE.md"), "@a.md");
    write(config.resolve("a.md"), "x");
    TreeMap<String, String> before = snapshot();
    collect();
    assertEquals(before, snapshot());
  }

  private ExtensionInventory collect(Path... projects) {
    return ExtensionInventory.collect(config, home, List.of(projects));
  }

  private Path repository(String name) throws IOException {
    Path root = dir.resolve(name);
    Files.createDirectories(root.resolve(".git"));
    return root;
  }

  private static String install(String id, Path path, String rest) {
    return "\"" + id + "\":[{\"installPath\":\"" + path + "\"," + rest + "}]";
  }

  private void installed(String entry) throws IOException {
    write(config.resolve("plugins/installed_plugins.json"), "{\"version\":2,\"plugins\":{" + entry + "}}");
  }

  private static void write(Path file, String text) throws IOException {
    Files.createDirectories(file.getParent());
    Files.writeString(file, text);
  }

  private static List<String> names(List<ExtensionItem> items, Kind kind) {
    return items.stream().filter(i -> i.kind() == kind).map(ExtensionItem::name).sorted().toList();
  }

  private static ExtensionItem item(List<ExtensionItem> items, String name) {
    return items.stream().filter(i -> i.name().equals(name)).findFirst().orElseThrow();
  }

  private TreeMap<String, String> snapshot() throws IOException {
    TreeMap<String, String> state = new TreeMap<>();
    try (Stream<Path> files = Files.walk(dir)) {
      for (Path file : files.toList()) {
        state.put(
            file.toString(),
            Files.getLastModifiedTime(file) + (Files.isRegularFile(file) ? Files.readString(file) : ""));
      }
    }
    return state;
  }
}
