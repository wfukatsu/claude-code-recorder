package dev.ccrec.extensions;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ArrayNode;
import com.fasterxml.jackson.databind.node.ObjectNode;
import dev.ccrec.cli.ActiveSessions;
import dev.ccrec.content.ContentCodec;
import dev.ccrec.extensions.ExtensionItem.Kind;
import dev.ccrec.extensions.ExtensionUsage.How;
import dev.ccrec.extensions.ExtensionUsage.Signal;
import dev.ccrec.extensions.ExtensionUsage.Use;
import dev.ccrec.model.SessionRecord;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.FileVisitResult;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.SimpleFileVisitor;
import java.nio.file.attribute.BasicFileAttributes;
import java.util.ArrayList;
import java.util.Collection;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.TreeMap;
import java.util.concurrent.ConcurrentHashMap;
import java.util.function.Supplier;
import java.util.stream.Collectors;

/**
 * What is installed, set against what the recordings show in use. It keeps what it found in memory
 * only, and gives out the text of a file only by the id of an item it has listed.
 */
public final class ExtensionReport {

  private static final ObjectMapper JSON = new ObjectMapper();
  private static final int MOST_BODY_BYTES = 1 << 20;
  private static final int MOST_FILES = 500;

  /**
   * @param config Claude Code's own folder
   * @param managed where an organization's settings are
   */
  public record Places(Path config, Path home, Path managed) {
    public static Places ofThisMachine() {
      Path home = Path.of(System.getProperty("user.home"));
      String config = System.getenv("CLAUDE_CONFIG_DIR");
      return new Places(
          config == null || config.isBlank() ? home.resolve(".claude") : Path.of(config),
          home,
          ExtensionSettings.managedFolder());
    }
  }

  private record Known(ExtensionItem item, ExtensionState state) {}

  private record Installed(Map<String, Known> items, int unreadable) {}

  private final Places places;
  private volatile Installed installed;
  /** Files that only the recordings led to, listed with the usage. */
  private final Map<String, Known> found = new ConcurrentHashMap<>();

  public ExtensionReport(Places places) {
    this.places = places;
  }

  // ---- what is installed --------------------------------------------------------------------

  /** Looks again at what is installed. @param workingFolders where this machine's sessions ran */
  public ObjectNode list(Collection<Path> workingFolders) {
    Installed now = collect(workingFolders);
    ObjectNode node = JSON.createObjectNode();
    node.put("unreadable", now.unreadable());
    ArrayNode items = node.putArray("items");
    now.items().values().forEach(known -> items.add(item(known)));
    return node;
  }

  private Installed collect(Collection<Path> workingFolders) {
    ExtensionInventory inventory = ExtensionInventory.collect(places.config(), places.home(), workingFolders);
    Installed now =
        new Installed(judged(inventory.items(), settings(inventory.items(), workingFolders)), inventory.unreadable());
    installed = now;
    return now;
  }

  private ExtensionSettings settings(List<ExtensionItem> items, Collection<Path> workingFolders) {
    Set<Path> projects = new LinkedHashSet<>();
    workingFolders.stream().filter(Files::isDirectory).map(ExtensionInventory::projectOf).forEach(projects::add);
    for (ExtensionItem item : items) {
      if (item.project() != null) {
        projects.add(item.project());
      }
      if (item.plugin() != null) {
        projects.addAll(item.plugin().projects());
      }
    }
    return ExtensionSettings.read(places.config(), places.managed(), projects);
  }

  private static Map<String, Known> judged(List<ExtensionItem> items, ExtensionSettings settings) {
    Map<String, ExtensionState> states = ExtensionState.of(items, settings);
    Map<String, Known> judged = new LinkedHashMap<>();
    items.forEach(item -> judged.put(item.id(), new Known(item, states.get(item.id()))));
    return judged;
  }

  private static ObjectNode item(Known known) {
    ExtensionItem item = known.item();
    ExtensionState state = known.state();
    ObjectNode node = JSON.createObjectNode();
    node.put("id", item.id());
    node.put("kind", lower(item.kind()));
    node.put("name", item.name());
    node.put("otherName", item.otherName());
    node.put("description", item.description());
    node.put("path", item.file().toString());
    node.put("scope", lower(item.scope()));
    node.put("project", item.project() == null ? null : item.project().toString());
    if (item.plugin() != null) {
      ObjectNode plugin = node.putObject("plugin");
      plugin.put("id", item.plugin().id());
      plugin.put("version", item.plugin().version());
      paths(plugin.putArray("projects"), item.plugin().projects());
    }
    node.put("installed", "installed");
    node.put("enabled", lower(state.enabled()));
    node.put("reason", state.reason() == null ? null : lower(state.reason()));
    node.put("setting", state.setting());
    state.hiddenBy().forEach(node.putArray("hiddenBy")::add);
    paths(node.putArray("differsIn"), state.differsIn());
    return node;
  }

  private static void paths(ArrayNode array, Collection<Path> paths) {
    paths.forEach(path -> array.add(path.toString()));
  }

  private static String lower(Enum<?> value) {
    return value.name().toLowerCase(Locale.ROOT);
  }

  // ---- one item -----------------------------------------------------------------------------

  /** An item with its text, if the id is of one that was listed or would be, and its file is there. */
  public Optional<ObjectNode> detail(String id, Supplier<? extends Collection<Path>> workingFolders) {
    Known known = known(id);
    if (known == null) {
      collect(workingFolders.get());
      known = known(id);
    }
    if (known == null || !Files.isRegularFile(known.item().file())) {
      return Optional.empty();
    }
    ExtensionItem item = known.item();
    ObjectNode node = JSON.createObjectNode();
    node.set("item", item(known));
    try (InputStream in = Files.newInputStream(item.file())) {
      byte[] body = in.readNBytes(MOST_BODY_BYTES + 1);
      node.put("body", new String(body, 0, Math.min(body.length, MOST_BODY_BYTES), StandardCharsets.UTF_8));
      node.put("cut", body.length > MOST_BODY_BYTES);
    } catch (IOException e) {
      return Optional.empty();
    }
    item.paths().forEach(node.putArray("appliesTo")::add);
    node.put("importedBy", item.importedBy() == null ? null : item.importedBy().toString());
    if (item.kind() == Kind.SKILL) {
      files(item, node);
    }
    return Optional.of(node);
  }

  private Known known(String id) {
    Installed now = installed;
    Known known = now == null ? null : now.items().get(id);
    return known != null ? known : found.get(id);
  }

  /**
   * The files beside a SKILL.md, up to a number that can be shown. None when a repository links the
   * folder to one outside itself: the names there are not the repository's to show.
   */
  private static void files(ExtensionItem skill, ObjectNode node) {
    TreeMap<String, Long> files = new TreeMap<>();
    boolean[] more = new boolean[1];
    try {
      Path folder = skill.file().getParent().toRealPath();
      if (skill.project() != null && !folder.startsWith(skill.project().toRealPath())) {
        node.putArray("files");
        node.put("moreFiles", false);
        return;
      }
      Files.walkFileTree(
          folder,
          new SimpleFileVisitor<>() {
            @Override
            public FileVisitResult visitFile(Path file, BasicFileAttributes attributes) {
              if (file.equals(folder.resolve("SKILL.md"))) {
                return FileVisitResult.CONTINUE;
              }
              if (files.size() == MOST_FILES) {
                more[0] = true;
                return FileVisitResult.TERMINATE;
              }
              files.put(folder.relativize(file).toString(), attributes.size());
              return FileVisitResult.CONTINUE;
            }

            @Override
            public FileVisitResult visitFileFailed(Path file, IOException e) {
              return FileVisitResult.CONTINUE;
            }
          });
    } catch (IOException e) {
      more[0] = true;
    }
    ArrayNode array = node.putArray("files");
    files.forEach((path, bytes) -> array.addObject().put("path", path).put("bytes", bytes));
    node.put("moreFiles", more[0]);
  }

  // ---- what was used ------------------------------------------------------------------------

  /**
   * The usage of every item by its id, and the items only the recordings know.
   *
   * @param workingFolders where this machine's sessions ran; null when the recordings are another
   *     person's, and nothing of this machine is to be said
   * @param excluded the kinds of record that are not kept now
   */
  public ObjectNode usage(ExtensionUsage usage, Collection<Path> workingFolders, Set<String> excluded) {
    Match match = new Match(usage);
    if (workingFolders != null) {
      Installed now = installed;
      match.installed(now != null ? now : collect(workingFolders));
      match.found(workingFolders);
    }
    match.run();

    ObjectNode node = JSON.createObjectNode();
    node.put("sessionsScanned", usage.sessions().size());
    node.put("capped", usage.capped());
    ArrayNode items = node.putArray("items");
    ObjectNode byId = node.putObject("usage");
    Set<Path> ranIn = workingFolders == null ? Set.of() : projects(usage.sessions());
    Set<String> sessions = new HashSet<>();
    for (Row row : match.rows.values()) {
      if (row.known == null) {
        ObjectNode item = items.addObject();
        item.put("id", row.id);
        item.put("kind", lower(row.kind));
        item.put("name", row.name);
        item.put("path", row.paths.size() == 1 ? row.paths.iterator().next() : null);
        if (workingFolders != null) {
          item.put("installed", "recorded");
        }
      } else if (match.foundNow.contains(row.id)) {
        items.add(item(row.known));
      }
      ObjectNode used = byId.putObject(row.id);
      used.put("usage", row.usage(usage.signals(), excluded, ranIn));
      row.exact.write(used);
      if (row.unsure.any()) {
        row.unsure.write(used.putObject("ambiguous"));
      }
      if (!row.spent.isEmpty()) {
        used.set("spent", sum(row.spent));
      }
      if (row.spentShared) {
        used.put("spentShared", true);
      }
      sessions.addAll(row.exact.sessions.keySet());
      sessions.addAll(row.unsure.sessions.keySet());
    }
    ObjectNode sessionsNode = node.putObject("sessions");
    for (SessionRecord session : usage.sessions()) {
      if (sessions.contains(session.sessionId())) {
        ObjectNode of = sessionsNode.putObject(session.sessionId());
        of.put("title", session.title());
        of.put("startedAt", session.startedAt());
        of.put("lastAt", ActiveSessions.lastActivity(session));
        of.put("projectPath", session.projectPath());
      }
    }
    return node;
  }

  private static Set<Path> projects(List<SessionRecord> sessions) {
    return sessions.stream()
        .map(SessionRecord::projectPath)
        .filter(path -> path != null && !path.isBlank())
        .distinct()
        .map(path -> ExtensionInventory.projectOf(Path.of(path)))
        .collect(Collectors.toSet());
  }

  /** The rows of the skill usage for the names one skill answers to. */
  private static ObjectNode sum(List<JsonNode> rows) {
    ObjectNode sum = JSON.createObjectNode();
    Double cost = null;
    boolean unpriced = false;
    long attributed = 0;
    long inferred = 0;
    for (JsonNode row : rows) {
      if (row.path("estCostUsd").isNumber()) {
        cost = (cost == null ? 0 : cost) + row.path("estCostUsd").asDouble();
      }
      unpriced |= row.path("hasUnpricedModel").asBoolean();
      attributed += row.path("attributedMessages").asLong();
      inferred += row.path("inferredMessages").asLong();
    }
    sum.put("estCostUsd", cost);
    sum.put("hasUnpricedModel", unpriced);
    sum.put("attributedMessages", attributed);
    sum.put("inferredMessages", inferred);
    return sum;
  }

  private static final class Sum {
    long count;
    long lastAt;
    final Map<String, Integer> sessions = new LinkedHashMap<>();

    void add(Use use) {
      count += use.count();
      lastAt = Math.max(lastAt, use.lastAt());
      use.sessions().forEach((session, times) -> sessions.merge(session, times, Integer::sum));
    }

    boolean any() {
      return !sessions.isEmpty();
    }

    void write(ObjectNode node) {
      node.put("count", count);
      node.put("lastAt", any() ? lastAt : null);
      ArrayNode array = node.putArray("sessions");
      sessions.forEach((id, times) -> array.addObject().put("id", id).put("count", times));
    }
  }

  private static final class Row {
    final String id;
    final Kind kind;
    final String name;
    final Known known;
    /** Where the recordings saw it, when that is all there is. */
    final Set<String> paths = new LinkedHashSet<>();

    final Sum exact = new Sum();
    /** Uses that were of this item or of another of its name. */
    final Sum unsure = new Sum();

    final List<JsonNode> spent = new ArrayList<>();
    boolean spentShared;

    Row(String id, Kind kind, String name, Known known) {
      this.id = id;
      this.kind = kind;
      this.name = name;
      this.known = known;
    }

    /** @param ranIn the projects the sessions looked at ran in */
    String usage(Set<Signal> signals, Set<String> excluded, Set<Path> ranIn) {
      if (exact.count > 0) {
        return kind == Kind.RULE || kind == Kind.INSTRUCTIONS ? "loaded" : "used";
      }
      if (exact.any()) {
        return "used_uncounted";
      }
      return !unsure.any() && couldBeUsed(ranIn) && wouldShow(signals, excluded) ? "none" : "undecidable";
    }

    /** Whether a session ran where this item is there: that of a project is only there in the project. */
    private boolean couldBeUsed(Set<Path> ranIn) {
      if (known == null) {
        return true;
      }
      ExtensionItem item = known.item();
      List<Path> only =
          item.project() != null ? List.of(item.project()) : item.plugin() != null ? item.plugin().projects() : List.of();
      return only.isEmpty() || only.stream().map(ExtensionInventory::projectOf).anyMatch(ranIn::contains);
    }

    /** Whether a use of this item would be in the recordings. */
    private boolean wouldShow(Set<Signal> signals, Set<String> excluded) {
      return switch (kind) {
        case SKILL -> called(signals, excluded) && typed(signals, excluded);
        case AGENT -> called(signals, excluded);
        case COMMAND -> typed(signals, excluded);
        case INSTRUCTIONS -> signals.contains(Signal.INSTRUCTIONS) && kept("instructions", excluded);
        case RULE ->
            known != null && !known.item().paths().isEmpty()
                ? signals.contains(Signal.NESTED_MEMORY) && kept("nested_memory", excluded)
                : signals.contains(Signal.RULE_AT_START) && kept("instructions", excluded);
      };
    }

    private static boolean called(Set<Signal> signals, Set<String> excluded) {
      return signals.contains(Signal.TOOL_USE) && !excluded.contains("tool_use");
    }

    private static boolean typed(Set<Signal> signals, Set<String> excluded) {
      return signals.contains(Signal.USER_PROMPT) && !excluded.contains("user_prompt");
    }

    private static boolean kept(String subtype, Set<String> excluded) {
      return !excluded.contains("context") && !excluded.contains("context/" + subtype);
    }
  }

  private final class Match {
    final ExtensionUsage usage;
    final Map<String, Row> rows = new LinkedHashMap<>();
    final Set<String> foundNow = new HashSet<>();
    private final List<ExtensionItem> installedItems = new ArrayList<>();
    private final Map<String, List<Row>> byName = new HashMap<>();
    private final Map<String, List<Row>> byPath = new HashMap<>();
    private final Map<String, List<Row>> byRealPath = new HashMap<>();

    Match(ExtensionUsage usage) {
      this.usage = usage;
    }

    void installed(Installed installed) {
      installed.items().values().forEach(this::add);
    }

    private void add(Known known) {
      ExtensionItem item = known.item();
      Row row = new Row(item.id(), item.kind(), item.name(), known);
      rows.put(row.id, row);
      installedItems.add(item);
      name(row, item.name());
      if (item.otherName() != null) {
        name(row, item.otherName());
      }
      Path path = item.kind() == Kind.SKILL ? item.file().getParent() : item.file();
      byPath.computeIfAbsent(key(path), k -> new ArrayList<>()).add(row);
      try {
        byRealPath.computeIfAbsent(key(path.toRealPath()), k -> new ArrayList<>()).add(row);
      } catch (IOException e) {
        // Gone since it was listed.
      }
    }

    private void name(Row row, String name) {
      byName.computeIfAbsent(row.kind + "\n" + name, k -> new ArrayList<>()).add(row);
    }

    private static String key(Path path) {
      return ExtensionUsage.withoutVersion(path.toString());
    }

    /** Adds the rules and instructions that were loaded, are there, and are not in the list. */
    void found(Collection<Path> workingFolders) {
      List<ExtensionItem> more = new ArrayList<>();
      for (Use use : usage.uses()) {
        if (use.how() != How.RULE && use.how() != How.INSTRUCTIONS
            || use.path().indexOf('\0') >= 0
            || !at(use.path()).isEmpty()) {
          continue;
        }
        Path file = Path.of(use.path()).normalize();
        // A recording can name any file; only Markdown is taken for instructions.
        if (file.isAbsolute() && file.toString().endsWith(".md") && Files.isRegularFile(file)) {
          Kind kind = use.how() == How.RULE ? Kind.RULE : Kind.INSTRUCTIONS;
          ExtensionInventory.found(kind, file, places.config(), places.home()).ifPresent(more::add);
        }
      }
      if (more.isEmpty()) {
        return;
      }
      List<ExtensionItem> all = new ArrayList<>(installedItems);
      all.addAll(more);
      Map<String, Known> judged = judged(all, settings(all, workingFolders));
      for (ExtensionItem item : more) {
        if (foundNow.add(item.id())) {
          Known known = judged.get(item.id());
          found.put(item.id(), known);
          add(known);
        }
      }
    }

    void run() {
      Set<String> skills = new HashSet<>();
      for (Use use : usage.uses()) {
        if (use.how() == How.SKILL || use.how() == How.ATTRIBUTED) {
          skills.add(use.name());
        }
      }
      for (Use use : usage.uses()) {
        switch (use.how()) {
          case SKILL -> give(skill(use), Kind.SKILL, use);
          case TYPED -> {
            // Only a skill is followed by its folder.
            boolean skill = use.path() != null || skills.contains(use.name()) || !named(Kind.SKILL, use.name()).isEmpty();
            give(skill ? skill(use) : named(Kind.COMMAND, use.name()), skill ? Kind.SKILL : Kind.COMMAND, use);
          }
          case AGENT -> give(named(Kind.AGENT, use.name()), Kind.AGENT, use);
          case RULE -> give(at(use.path()), Kind.RULE, use);
          case INSTRUCTIONS -> give(at(use.path()), Kind.INSTRUCTIONS, use);
          case ATTRIBUTED -> {} // below, once the calls are known
        }
      }
      for (Use use : usage.uses()) {
        if (use.how() == How.ATTRIBUTED) {
          List<Row> rows = named(Kind.SKILL, use.name());
          if (rows.stream().noneMatch(row -> row.exact.any() || row.unsure.any())) {
            give(rows, Kind.SKILL, use);
          }
        }
      }
      usage
          .spent()
          .forEach(
              (name, row) -> {
                List<Row> rows = named(Kind.SKILL, name);
                if (rows.size() == 1) {
                  rows.get(0).spent.add(row);
                } else {
                  rows.forEach(each -> each.spentShared = true);
                }
              });
    }

    private List<Row> skill(Use use) {
      if (use.path() != null) {
        List<Row> there = at(use.path());
        List<Row> ofTheName = there.stream().filter(named(Kind.SKILL, use.name())::contains).toList();
        if (!there.isEmpty()) {
          return ofTheName.isEmpty() ? there : ofTheName;
        }
        if (!use.name().contains(":")) {
          return recorded(use); // of another folder than any that is installed
        }
        // A plugin's items are told by its name, wherever this copy of the plugin was.
      }
      return named(Kind.SKILL, use.name()).stream().filter(row -> row.known != null).toList();
    }

    private List<Row> recorded(Use use) {
      return named(Kind.SKILL, use.name()).stream().filter(row -> row.known == null).toList();
    }

    private List<Row> named(Kind kind, String name) {
      return byName.getOrDefault(kind + "\n" + name, List.of());
    }

    private List<Row> at(String path) {
      String key = ExtensionUsage.withoutVersion(path);
      List<Row> rows = byPath.getOrDefault(key, List.of());
      return rows.isEmpty() ? byRealPath.getOrDefault(key, List.of()) : rows;
    }

    private void give(List<Row> rows, Kind kind, Use use) {
      if (rows.isEmpty()) {
        onlyRecorded(kind, use).exact.add(use);
      } else if (rows.size() == 1) {
        rows.get(0).exact.add(use);
      } else {
        rows.forEach(row -> row.unsure.add(use));
      }
    }

    private Row onlyRecorded(Kind kind, Use use) {
      String name = use.name() != null ? use.name() : shown(use.path());
      String id = ContentCodec.hash("recorded\n" + kind + "\n" + name).substring(0, 32);
      Row row = rows.get(id);
      if (row == null) {
        row = new Row(id, kind, name, null);
        rows.put(id, row);
        name(row, name);
      }
      if (use.path() != null) {
        row.paths.add(use.path());
      }
      return row;
    }

    private String shown(String path) {
      String home = places.home() + "/";
      return path.startsWith(home) ? "~/" + path.substring(home.length()) : path;
    }
  }
}
