package dev.ccrec.extensions;

import dev.ccrec.extensions.ExtensionItem.Kind;
import dev.ccrec.extensions.ExtensionItem.Scope;
import java.io.IOException;
import java.nio.file.FileSystems;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.regex.PatternSyntaxException;

/**
 * Whether Claude Code would use an item, by the settings on this machine and by the items that share
 * its name. A person's and a plugin's items are judged by the person's settings, a project's by the
 * project's as well.
 *
 * @param reason why, or null when nothing speaks against it
 * @param setting the value that decided, or null
 * @param hiddenBy the ids of the items used in its place
 * @param differsIn the projects where the answer is another one
 */
public record ExtensionState(
    Enabled enabled, Reason reason, String setting, List<String> hiddenBy, List<Path> differsIn) {

  public enum Enabled {
    ENABLED,
    DISABLED,
    /** Nothing turned it off; another of the same name comes first. */
    HIDDEN,
    UNKNOWN
  }

  public enum Reason {
    SKILL_OVERRIDE,
    PLUGIN_DISABLED,
    PLUGIN_NOT_LISTED,
    AGENT_DENIED,
    EXCLUDED,
    SAME_NAME_SKILL,
    /** Which of several comes first is not documented. */
    SAME_NAME,
    /** An AGENTS.md beside a CLAUDE.md is read only if the person chose so. */
    CLAUDE_MD_FIRST,
    SETTINGS_UNREADABLE
  }

  /** The state of every item, by id. */
  static Map<String, ExtensionState> of(List<ExtensionItem> items, ExtensionSettings settings) {
    Map<String, ExtensionState> states = new LinkedHashMap<>();
    for (ExtensionItem item : items) {
      states.put(item.id(), bySettings(item, settings));
    }
    Map<String, List<ExtensionItem>> sameName = new HashMap<>();
    for (ExtensionItem item : items) {
      if (item.kind() == Kind.SKILL || item.kind() == Kind.COMMAND || item.kind() == Kind.AGENT) {
        // Skills and commands answer to the same names.
        sameName.computeIfAbsent((item.kind() == Kind.AGENT) + "\n" + item.name(), k -> new ArrayList<>()).add(item);
      }
    }
    for (List<ExtensionItem> group : sameName.values()) {
      for (ExtensionItem item : group) {
        ExtensionState own = states.get(item.id());
        if (group.size() > 1 && own.enabled() == Enabled.ENABLED) {
          states.put(item.id(), amongTheSameName(item, own, group, states));
        }
      }
    }
    for (ExtensionItem item : items) {
      if (isUnimportedAgentsMd(item)
          && states.get(item.id()).enabled() == Enabled.ENABLED
          && items.stream().anyMatch(other -> standsBefore(other, item))) {
        states.put(item.id(), new ExtensionState(Enabled.UNKNOWN, Reason.CLAUDE_MD_FIRST, null, List.of(), List.of()));
      }
    }
    return states;
  }

  // ---- by the settings ----------------------------------------------------------------------

  private record Answer(Enabled enabled, Reason reason, String setting) {
    static final Answer YES = new Answer(Enabled.ENABLED, null, null);
    static final Answer OPEN = new Answer(Enabled.UNKNOWN, Reason.SETTINGS_UNREADABLE, null);
  }

  private static ExtensionState bySettings(ExtensionItem item, ExtensionSettings settings) {
    if (item.scope() == Scope.PROJECT) {
      return state(answer(item, settings, item.project()), List.of());
    }
    List<Path> installedFor = item.plugin() == null ? List.of() : item.plugin().projects();
    if (installedFor.isEmpty()) {
      Answer answer = answer(item, settings, null);
      return state(answer, others(item, settings, answer, settings.projects()));
    }
    // Enabled where at least one of its projects has it enabled.
    Answer answer = null;
    for (Path project : installedFor) {
      Answer there = answer(item, settings, project);
      if (answer == null || there.enabled() == Enabled.ENABLED) {
        answer = there;
      }
    }
    return state(answer, others(item, settings, answer, installedFor));
  }

  private static ExtensionState state(Answer answer, List<Path> differsIn) {
    return new ExtensionState(answer.enabled(), answer.reason(), answer.setting(), List.of(), differsIn);
  }

  private static List<Path> others(
      ExtensionItem item, ExtensionSettings settings, Answer answer, Iterable<Path> projects) {
    List<Path> others = new ArrayList<>();
    for (Path project : projects) {
      Enabled there = answer(item, settings, project).enabled();
      if (there != answer.enabled() && there != Enabled.UNKNOWN) {
        others.add(project);
      }
    }
    return others;
  }

  private static Answer answer(ExtensionItem item, ExtensionSettings settings, Path project) {
    Answer answer = Answer.YES;
    if (item.plugin() != null) {
      ExtensionSettings.Found plugin = settings.first("enabledPlugins", item.plugin().id(), project);
      if (plugin.open()) {
        return Answer.OPEN;
      }
      if (plugin.value() == null) {
        return new Answer(Enabled.UNKNOWN, Reason.PLUGIN_NOT_LISTED, null);
      }
      if (plugin.value().equals("false")) {
        return new Answer(Enabled.DISABLED, Reason.PLUGIN_DISABLED, null);
      }
    } else if (item.kind() == Kind.SKILL) {
      ExtensionSettings.Found override = settings.first("skillOverrides", item.name(), project);
      if (override.value() == null && !override.open() && item.otherName() != null) {
        override = settings.first("skillOverrides", item.otherName(), project);
      }
      if (override.open()) {
        return Answer.OPEN;
      }
      if (override.value() != null && !override.value().equals("on")) {
        boolean off = override.value().equals("off");
        answer = new Answer(off ? Enabled.DISABLED : Enabled.ENABLED, Reason.SKILL_OVERRIDE, override.value());
      }
      return answer;
    }
    if (item.kind() == Kind.AGENT) {
      List<String> denied = settings.all(project, "permissions", "deny");
      if (denied.contains("Agent(" + item.name() + ")") || denied.contains("Agent")) {
        return new Answer(Enabled.DISABLED, Reason.AGENT_DENIED, null);
      }
    }
    if (item.kind() == Kind.RULE || item.kind() == Kind.INSTRUCTIONS) {
      for (String pattern : settings.all(project, "claudeMdExcludes")) {
        if (matches(pattern, item.file())) {
          return new Answer(Enabled.DISABLED, Reason.EXCLUDED, pattern);
        }
      }
    }
    return settings.unreadable(project) ? Answer.OPEN : answer;
  }

  /** A pattern excludes a file by the path it was found at or by the one a link leads to. */
  private static boolean matches(String pattern, Path file) {
    try {
      var matcher = FileSystems.getDefault().getPathMatcher("glob:" + pattern);
      return matcher.matches(file) || matcher.matches(file.toRealPath());
    } catch (IOException | PatternSyntaxException e) {
      return false;
    }
  }

  // ---- by the name --------------------------------------------------------------------------

  private static ExtensionState amongTheSameName(
      ExtensionItem item, ExtensionState own, List<ExtensionItem> group, Map<String, ExtensionState> states) {
    List<String> hiddenBy = new ArrayList<>();
    List<Path> differsIn = new ArrayList<>(own.differsIn());
    boolean open = false;
    for (ExtensionItem other : group) {
      if (other == item || !meet(item, other) || states.get(other.id()).enabled() == Enabled.DISABLED) {
        continue;
      }
      boolean skill = other.kind() == Kind.SKILL;
      if (item.kind() == Kind.SKILL) {
        // The person's comes before a project's. Two in one project are both loaded.
        if (skill && item.scope() == Scope.PROJECT && other.scope() == Scope.PERSONAL) {
          hiddenBy.add(other.id());
        }
      } else if (item.scope() == Scope.PERSONAL
          && other.scope() == Scope.PROJECT
          && (skill || item.kind() == Kind.AGENT)) {
        if (!differsIn.contains(other.project())) {
          differsIn.add(other.project());
        }
      } else if (skill) {
        hiddenBy.add(other.id());
      } else if (item.kind() == Kind.COMMAND || item.scope() == other.scope()) {
        open = true;
      }
    }
    if (!hiddenBy.isEmpty()) {
      return new ExtensionState(Enabled.HIDDEN, Reason.SAME_NAME_SKILL, null, hiddenBy, List.of());
    }
    if (open) {
      return new ExtensionState(Enabled.UNKNOWN, Reason.SAME_NAME, null, List.of(), List.of());
    }
    return new ExtensionState(own.enabled(), own.reason(), own.setting(), List.of(), differsIn);
  }

  /** Whether one session can see both. */
  private static boolean meet(ExtensionItem a, ExtensionItem b) {
    if (a.plugin() != null || b.plugin() != null) {
      return Objects.equals(a.plugin(), b.plugin());
    }
    return a.project() == null || b.project() == null || a.project().equals(b.project());
  }

  // ---- AGENTS.md ----------------------------------------------------------------------------

  private static boolean isUnimportedAgentsMd(ExtensionItem item) {
    return item.kind() == Kind.INSTRUCTIONS
        && item.scope() == Scope.PROJECT
        && item.importedBy() == null
        && item.file().endsWith("AGENTS.md");
  }

  /** Whether {@code other} is a CLAUDE.md of the same project, in the same folder or above. */
  private static boolean standsBefore(ExtensionItem other, ExtensionItem agents) {
    return other.kind() == Kind.INSTRUCTIONS
        && other.scope() == Scope.PROJECT
        && other.importedBy() == null
        && Arrays.asList("CLAUDE.md", "CLAUDE.local.md").contains(other.file().getFileName().toString())
        && agents.project().equals(other.project())
        && folder(agents.file()).startsWith(folder(other.file()));
  }

  /** The folder a file speaks for: {@code .claude/CLAUDE.md} is the same as {@code CLAUDE.md}. */
  private static Path folder(Path file) {
    Path folder = file.getParent();
    return folder.endsWith(".claude") ? folder.getParent() : folder;
  }
}
