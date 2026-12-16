package dev.ccrec.extensions;

import static org.junit.jupiter.api.Assertions.assertEquals;

import dev.ccrec.extensions.ExtensionItem.Kind;
import dev.ccrec.extensions.ExtensionItem.Plugin;
import dev.ccrec.extensions.ExtensionItem.Scope;
import dev.ccrec.extensions.ExtensionState.Enabled;
import dev.ccrec.extensions.ExtensionState.Reason;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class ExtensionStateTest {

  @TempDir Path dir;
  private Path config;
  private Path managed;
  private Path shop;
  private Path blog;

  @BeforeEach
  void folders() throws IOException {
    config = Files.createDirectories(dir.resolve("config"));
    managed = Files.createDirectories(dir.resolve("managed"));
    shop = Files.createDirectories(dir.resolve("shop"));
    blog = Files.createDirectories(dir.resolve("blog"));
  }

  @Test
  void aSkillIsTurnedOffByItsOwnSetting() throws IOException {
    user("{\"skillOverrides\":{\"off\":\"off\",\"short\":\"name-only\",\"renamed\":\"off\"}}");
    ExtensionItem off = personal(Kind.SKILL, "off");
    ExtensionItem shortened = personal(Kind.SKILL, "short");
    ExtensionItem plain = personal(Kind.SKILL, "plain");
    ExtensionItem twoNames = item(Kind.SKILL, "folder", "renamed", Scope.PERSONAL, null, null, "folder");
    Map<String, ExtensionState> states = judge(off, shortened, plain, twoNames);

    assertState(Enabled.DISABLED, Reason.SKILL_OVERRIDE, states.get(off.id()));
    assertState(Enabled.ENABLED, Reason.SKILL_OVERRIDE, states.get(shortened.id()));
    assertEquals("name-only", states.get(shortened.id()).setting());
    assertState(Enabled.ENABLED, null, states.get(plain.id()));
    assertState(Enabled.DISABLED, Reason.SKILL_OVERRIDE, states.get(twoNames.id()));
  }

  @Test
  void aProjectThatSetsItDifferentlyIsNamedAndDoesNotChangeTheAnswer() throws IOException {
    local(shop, "{\"skillOverrides\":{\"tidy\":\"off\"}}");
    project(blog, "{\"skillOverrides\":{\"tidy\":\"on\"}}");
    ExtensionItem tidy = personal(Kind.SKILL, "tidy");
    ExtensionState state = judge(tidy).get(tidy.id());
    assertState(Enabled.ENABLED, null, state);
    assertEquals(List.of(shop), state.differsIn());
  }

  @Test
  void theNearestSettingWins() throws IOException {
    user("{\"skillOverrides\":{\"a\":\"off\",\"b\":\"off\",\"c\":\"on\"}}");
    project(shop, "{\"skillOverrides\":{\"a\":\"on\",\"b\":\"on\"}}");
    local(shop, "{\"skillOverrides\":{\"a\":\"off\"}}");
    Files.writeString(managed.resolve("managed-settings.json"), "{\"skillOverrides\":{\"c\":\"on\"}}");
    Files.createDirectories(managed.resolve("managed-settings.d"));
    Files.writeString(managed.resolve("managed-settings.d/10-all.json"), "{\"skillOverrides\":{\"c\":\"on\"}}");
    Files.writeString(managed.resolve("managed-settings.d/20-team.json"), "{\"skillOverrides\":{\"c\":\"off\"}}");
    ExtensionItem a = own(Kind.SKILL, "a", shop);
    ExtensionItem b = own(Kind.SKILL, "b", shop);
    ExtensionItem c = own(Kind.SKILL, "c", shop);
    Map<String, ExtensionState> states = judge(a, b, c);
    assertEquals(Enabled.DISABLED, states.get(a.id()).enabled());
    assertEquals(Enabled.ENABLED, states.get(b.id()).enabled());
    assertEquals(Enabled.DISABLED, states.get(c.id()).enabled());
  }

  @Test
  void aPluginsItemsFollowThePluginAndNothingElse() throws IOException {
    user("{\"enabledPlugins\":{\"on@m\":true,\"off@m\":false},\"skillOverrides\":{\"on:tidy\":\"off\",\"tidy\":\"off\"}}");
    ExtensionItem on = plugin(Kind.SKILL, "on", "tidy");
    ExtensionItem off = plugin(Kind.SKILL, "off", "tidy");
    ExtensionItem unlisted = plugin(Kind.AGENT, "new", "tidy");
    Map<String, ExtensionState> states = judge(on, off, unlisted);
    assertState(Enabled.ENABLED, null, states.get(on.id()));
    assertState(Enabled.DISABLED, Reason.PLUGIN_DISABLED, states.get(off.id()));
    assertState(Enabled.UNKNOWN, Reason.PLUGIN_NOT_LISTED, states.get(unlisted.id()));
  }

  @Test
  void aPluginInstalledForAProjectIsJudgedByThatProject() throws IOException {
    user("{\"enabledPlugins\":{\"kit@m\":false}}");
    project(shop, "{\"enabledPlugins\":{\"kit@m\":true}}");
    ExtensionItem there = plugin(Kind.SKILL, "kit", "tidy", shop);
    ExtensionItem both = item(Kind.SKILL, "kit:both", null, Scope.PLUGIN, null, new Plugin("kit@m", "kit", "1", List.of(shop, blog)), "both");
    Map<String, ExtensionState> states = judge(there, both);
    assertState(Enabled.ENABLED, null, states.get(there.id()));
    assertState(Enabled.ENABLED, null, states.get(both.id()));
    assertEquals(List.of(blog), states.get(both.id()).differsIn());
  }

  @Test
  void aPersonalSkillHidesAProjectsOfTheSameName() {
    ExtensionItem mine = personal(Kind.SKILL, "deploy");
    ExtensionItem shops = own(Kind.SKILL, "deploy", shop);
    Map<String, ExtensionState> states = judge(mine, shops);
    assertState(Enabled.ENABLED, null, states.get(mine.id()));
    assertState(Enabled.HIDDEN, Reason.SAME_NAME_SKILL, states.get(shops.id()));
    assertEquals(List.of(mine.id()), states.get(shops.id()).hiddenBy());
  }

  @Test
  void aSkillHidesACommandOfTheSameName() {
    ExtensionItem skill = personal(Kind.SKILL, "deploy");
    ExtensionItem command = personal(Kind.COMMAND, "deploy");
    ExtensionItem shopSkill = own(Kind.SKILL, "ship", shop);
    ExtensionItem everywhere = personal(Kind.COMMAND, "ship");
    Map<String, ExtensionState> states = judge(skill, command, shopSkill, everywhere);
    assertState(Enabled.HIDDEN, Reason.SAME_NAME_SKILL, states.get(command.id()));
    assertEquals(List.of(skill.id()), states.get(command.id()).hiddenBy());
    // Only in the shop is there a skill before it.
    assertState(Enabled.ENABLED, null, states.get(everywhere.id()));
    assertEquals(List.of(shop), states.get(everywhere.id()).differsIn());
  }

  @Test
  void whatIsTurnedOffHidesNothing() throws IOException {
    user("{\"skillOverrides\":{\"deploy\":\"off\"}}");
    project(shop, "{\"skillOverrides\":{\"deploy\":\"on\"}}");
    ExtensionItem off = personal(Kind.SKILL, "deploy");
    ExtensionItem command = personal(Kind.COMMAND, "deploy");
    ExtensionItem shops = own(Kind.SKILL, "deploy", shop);
    Map<String, ExtensionState> states = judge(off, command, shops);
    assertEquals(Enabled.DISABLED, states.get(off.id()).enabled());
    assertState(Enabled.ENABLED, null, states.get(command.id()));
    assertEquals(Enabled.ENABLED, states.get(shops.id()).enabled());
  }

  @Test
  void whichOfTwoCommandsRunsIsNotKnown() {
    ExtensionItem mine = personal(Kind.COMMAND, "deploy");
    ExtensionItem shops = own(Kind.COMMAND, "deploy", shop);
    Map<String, ExtensionState> states = judge(mine, shops);
    assertState(Enabled.UNKNOWN, Reason.SAME_NAME, states.get(mine.id()));
    assertState(Enabled.UNKNOWN, Reason.SAME_NAME, states.get(shops.id()));
  }

  @Test
  void itemsOfDifferentProjectsAndPluginsDoNotMeet() {
    ExtensionItem shops = own(Kind.SKILL, "deploy", shop);
    ExtensionItem blogs = own(Kind.SKILL, "deploy", blog);
    ExtensionItem shopCommand = own(Kind.COMMAND, "make", shop);
    ExtensionItem blogSkill = own(Kind.SKILL, "make", blog);
    for (ExtensionState state : judge(shops, blogs, shopCommand, blogSkill).values()) {
      assertState(Enabled.ENABLED, null, state);
    }
  }

  @Test
  void aProjectsSubagentIsUsedThereAndThePersonsElsewhere() {
    ExtensionItem mine = personal(Kind.AGENT, "reviewer");
    ExtensionItem shops = own(Kind.AGENT, "reviewer", shop);
    Map<String, ExtensionState> states = judge(mine, shops);
    assertState(Enabled.ENABLED, null, states.get(mine.id()));
    assertEquals(List.of(shop), states.get(mine.id()).differsIn());
    assertState(Enabled.ENABLED, null, states.get(shops.id()));
    assertEquals(List.of(), states.get(shops.id()).differsIn());
  }

  @Test
  void twoSubagentsOfOneNameInOnePlaceAreNotTold() {
    ExtensionItem one = item(Kind.AGENT, "reviewer", null, Scope.PERSONAL, null, null, "a/reviewer");
    ExtensionItem two = item(Kind.AGENT, "reviewer", null, Scope.PERSONAL, null, null, "b/reviewer");
    for (ExtensionState state : judge(one, two).values()) {
      assertState(Enabled.UNKNOWN, Reason.SAME_NAME, state);
    }
  }

  @Test
  void aDeniedSubagentIsDisabled() throws IOException {
    user("{\"permissions\":{\"deny\":[\"Bash(rm *)\",\"Agent(reviewer)\"]}}");
    ExtensionItem denied = personal(Kind.AGENT, "reviewer");
    ExtensionItem other = personal(Kind.AGENT, "writer");
    Map<String, ExtensionState> states = judge(denied, other);
    assertState(Enabled.DISABLED, Reason.AGENT_DENIED, states.get(denied.id()));
    assertState(Enabled.ENABLED, null, states.get(other.id()));
  }

  @Test
  void rulesOfOneNameAreBothInEffect() {
    ExtensionItem mine = personal(Kind.RULE, "style");
    ExtensionItem shops = own(Kind.RULE, "style", shop);
    for (ExtensionState state : judge(mine, shops).values()) {
      assertState(Enabled.ENABLED, null, state);
    }
  }

  @Test
  void instructionsAndRulesCanBeExcludedByPath() throws IOException {
    project(shop, "{\"claudeMdExcludes\":[\"**/shop/CLAUDE.md\",\"**/.claude/rules/**\"]}");
    ExtensionItem claude = file(Kind.INSTRUCTIONS, shop, "CLAUDE.md");
    ExtensionItem rule = file(Kind.RULE, shop, ".claude/rules/style.md");
    ExtensionItem others = file(Kind.INSTRUCTIONS, blog, "CLAUDE.md");
    Map<String, ExtensionState> states = judge(claude, rule, others);
    assertState(Enabled.DISABLED, Reason.EXCLUDED, states.get(claude.id()));
    assertState(Enabled.DISABLED, Reason.EXCLUDED, states.get(rule.id()));
    assertState(Enabled.ENABLED, null, states.get(others.id()));
  }

  @Test
  void whetherAgentsMdIsReadBesideAClaudeMdIsNotKnown() {
    ExtensionItem claude = file(Kind.INSTRUCTIONS, shop, "CLAUDE.md");
    ExtensionItem beside = file(Kind.INSTRUCTIONS, shop, "api/AGENTS.md");
    ExtensionItem alone = file(Kind.INSTRUCTIONS, blog, "AGENTS.md");
    Map<String, ExtensionState> states = judge(claude, beside, alone);
    assertState(Enabled.UNKNOWN, Reason.CLAUDE_MD_FIRST, states.get(beside.id()));
    assertState(Enabled.ENABLED, null, states.get(alone.id()));
  }

  @Test
  void settingsThatCannotBeReadLeaveItOpen() throws IOException {
    user("{broken");
    local(shop, "{\"skillOverrides\":{\"known\":\"off\"}}");
    ExtensionItem skill = personal(Kind.SKILL, "tidy");
    ExtensionItem known = own(Kind.SKILL, "known", shop);
    ExtensionItem rule = personal(Kind.RULE, "style");
    Map<String, ExtensionState> states = judge(skill, known, rule);
    assertState(Enabled.UNKNOWN, Reason.SETTINGS_UNREADABLE, states.get(skill.id()));
    assertState(Enabled.UNKNOWN, Reason.SETTINGS_UNREADABLE, states.get(rule.id()));
    assertState(Enabled.DISABLED, Reason.SKILL_OVERRIDE, states.get(known.id()));
  }

  private Map<String, ExtensionState> judge(ExtensionItem... items) {
    return ExtensionState.of(List.of(items), ExtensionSettings.read(config, managed, List.of(shop, blog)));
  }

  private static void assertState(Enabled enabled, Reason reason, ExtensionState state) {
    assertEquals(enabled, state.enabled());
    assertEquals(reason, state.reason());
  }

  private ExtensionItem personal(Kind kind, String name) {
    return item(kind, name, null, Scope.PERSONAL, null, null, name);
  }

  private ExtensionItem own(Kind kind, String name, Path project) {
    return item(kind, name, null, Scope.PROJECT, project, null, name);
  }

  private ExtensionItem plugin(Kind kind, String plugin, String name, Path... projects) {
    return item(
        kind, plugin + ":" + name, null, Scope.PLUGIN, null, new Plugin(plugin + "@m", plugin, "1", List.of(projects)), name);
  }

  private ExtensionItem file(Kind kind, Path project, String inside) {
    Path file = project.resolve(inside);
    return new ExtensionItem(
        ExtensionItem.id(kind, file), kind, inside, null, "", file, Scope.PROJECT, project, null, List.of(), null);
  }

  private ExtensionItem item(
      Kind kind, String name, String other, Scope scope, Path project, Plugin plugin, String file) {
    Path path = dir.resolve(scope + "/" + (project == null ? "" : project.getFileName()) + (plugin == null ? "" : plugin.name()) + "/" + file + ".md");
    return new ExtensionItem(
        ExtensionItem.id(kind, path), kind, name, other, "", path, scope, project, plugin, List.of(), null);
  }

  private void user(String json) throws IOException {
    Files.writeString(config.resolve("settings.json"), json);
  }

  private void project(Path project, String json) throws IOException {
    Files.createDirectories(project.resolve(".claude"));
    Files.writeString(project.resolve(".claude/settings.json"), json);
  }

  private void local(Path project, String json) throws IOException {
    Files.createDirectories(project.resolve(".claude"));
    Files.writeString(project.resolve(".claude/settings.local.json"), json);
  }
}
