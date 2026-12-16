package dev.ccrec.extensions;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import dev.ccrec.extensions.ExtensionItem.Kind;
import dev.ccrec.extensions.ExtensionItem.Plugin;
import dev.ccrec.extensions.ExtensionItem.Scope;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.InvalidPathException;
import java.nio.file.Path;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Collection;
import java.util.Deque;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.function.BiConsumer;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.stream.Stream;

/**
 * The skills, commands, rules, instructions and subagents on this machine, found where Claude Code
 * looks for them. It only reads, and knows neither the recordings nor the server.
 *
 * @param unreadable how many files and folders were there but could not be read
 */
public record ExtensionInventory(List<ExtensionItem> items, int unreadable) {

  /**
   * @param config Claude Code's own folder: {@code CLAUDE_CONFIG_DIR}, or {@code ~/.claude}
   * @param home what {@code ~} stands for in an import
   * @param workingFolders where sessions ran; one that is gone is passed over
   */
  public static ExtensionInventory collect(Path config, Path home, Collection<Path> workingFolders) {
    Collector collector = new Collector(config.toAbsolutePath().normalize(), home.toAbsolutePath().normalize());
    collector.personal();
    collector.plugins();
    workingFolders.forEach(collector::project);
    return new ExtensionInventory(List.copyOf(collector.items.values()), collector.unreadable);
  }

  /** The top of the repository a folder is in, or the folder itself outside one. */
  public static Path projectOf(Path folder) {
    Path start = folder.toAbsolutePath().normalize();
    for (Path at = start; at != null; at = at.getParent()) {
      if (Files.exists(at.resolve(".git"))) {
        return at;
      }
    }
    return start;
  }

  /**
   * The item for a rule or an instruction file met outside the places {@link #collect} looks in, such
   * as a CLAUDE.md of a subfolder. Empty when it is not to be shown, see {@link Collector#showable}.
   */
  static Optional<ExtensionItem> found(Kind kind, Path file, Path config, Path home) {
    Collector collector = new Collector(config.toAbsolutePath().normalize(), home.toAbsolutePath().normalize());
    boolean personal = file.startsWith(collector.config);
    Path project = personal ? null : projectOf(file.getParent());
    if (project != null && !Files.exists(project.resolve(".git"))) {
      for (Path at = project; at != null; at = at.getParent()) {
        if (at.endsWith(".claude") && at.getParent() != null) {
          project = at.getParent();
          break;
        }
      }
    }
    Place place = new Place(personal ? Scope.PERSONAL : Scope.PROJECT, project, null);
    String name = collector.shown(file, personal ? collector.config : project);
    if (kind == Kind.RULE) {
      name = name.replaceFirst("^.*?(\\.claude/)?rules/", "").replaceFirst("\\.md$", "");
    }
    collector.add(kind, file, name, place);
    return collector.items.values().stream().findFirst();
  }

  private static final class Collector {

    private static final ObjectMapper JSON = new ObjectMapper();
    private static final int MOST_BYTES = 1 << 20;
    /** How many imports Claude Code follows from one file to the next. */
    private static final int MOST_HOPS = 4;
    private static final Pattern CODE =
        Pattern.compile("^ {0,3}(```|~~~).*?(?:^ {0,3}\\1|\\z)|(`+)[^`].*?\\2", Pattern.DOTALL | Pattern.MULTILINE);
    private static final Pattern IMPORT = Pattern.compile("(?<!\\S)@((?:\\\\ |\\S)+)");

    private final Path config;
    private final Path home;
    private final Map<String, ExtensionItem> items = new LinkedHashMap<>();
    /** Rules and instructions by path, so that a file imported twice, or found and imported, is listed once. */
    private final Set<Path> loaded = new HashSet<>();
    private int unreadable;

    Collector(Path config, Path home) {
      this.config = config;
      this.home = home;
    }

    void personal() {
      Place place = new Place(Scope.PERSONAL, null, null);
      folder(config, place);
      instructions(List.of(config.resolve("CLAUDE.md")), place, config);
    }

    void project(Path workingFolder) {
      Path folder = workingFolder.toAbsolutePath().normalize();
      if (!Files.isDirectory(folder)) {
        return;
      }
      Path top = projectOf(folder);
      Place place = new Place(Scope.PROJECT, top, null);
      List<Path> claude = new ArrayList<>();
      List<Path> agents = new ArrayList<>();
      for (Path level = folder; level != null && level.startsWith(top); level = level.getParent()) {
        Path settings = level.resolve(".claude");
        claude.add(level.resolve("CLAUDE.md"));
        claude.add(level.resolve("CLAUDE.local.md"));
        agents.add(level.resolve("AGENTS.md"));
        if (!sameFolder(settings, config)) {
          folder(settings, place);
          claude.add(settings.resolve("CLAUDE.md"));
          agents.add(settings.resolve("AGENTS.md"));
        }
      }
      // AGENTS.md last, so that one a CLAUDE.md imports is known to be imported.
      instructions(claude, place, top);
      instructions(agents, place, top);
    }

    private void folder(Path folder, Place place) {
      skills(folder.resolve("skills"), place);
      commands(folder.resolve("commands"), place);
      markdown(folder.resolve("agents"), (file, inside) -> agent(file, "", place));
      markdown(
          folder.resolve("rules"),
          (file, inside) -> {
            if (loaded.add(file)) {
              add(Kind.RULE, file, inside, place);
            }
          });
    }

    void plugins() {
      Path list = config.resolve("plugins").resolve("installed_plugins.json");
      record Install(String id, JsonNode entry, Set<Path> projects) {}
      Map<Path, Install> installs = new LinkedHashMap<>();
      json(list)
          .path("plugins")
          .fields()
          .forEachRemaining(
              plugin -> {
                for (JsonNode entry : plugin.getValue()) {
                  Path path = path(entry.path("installPath").asText(""));
                  if (path == null || !path.isAbsolute()) {
                    continue;
                  }
                  Path project = path(entry.path("projectPath").asText(""));
                  Install known = installs.get(path);
                  if (known == null) {
                    installs.put(
                        path,
                        new Install(
                            plugin.getKey(), entry, new LinkedHashSet<>(project == null ? List.of() : List.of(project))));
                  } else if (project == null) {
                    known.projects().clear(); // the person's install covers every project
                  } else if (!known.projects().isEmpty()) {
                    known.projects().add(project);
                  }
                }
              });
      installs.forEach((path, install) -> plugin(install.id(), path, install.entry(), List.copyOf(install.projects())));
    }

    /**
     * A plugin's folders, and what its manifest and its marketplace entry add to them or put in their
     * place: {@code skills} adds to the default folder, {@code commands} and {@code agents} replace it.
     */
    private void plugin(String id, Path root, JsonNode entry, List<Path> projects) {
      Path manifestFile = root.resolve(".claude-plugin").resolve("plugin.json");
      JsonNode manifest = json(manifestFile);
      JsonNode declared = entry.path("entryDeclarations");
      boolean declaredOnly =
          declared.path("strict").isBoolean()
              && !declared.path("strict").asBoolean()
              && (declared.has("skills") || declared.has("commands") || declared.has("agents"));
      String name = manifest.path("name").asText(id.replaceFirst("@[^@]*$", ""));
      Place place =
          new Place(Scope.PLUGIN, null, new Plugin(id, name, entry.path("version").asText(null), projects));
      JsonNode replacing = manifest.isObject() ? manifest : declared;

      if (!declaredOnly) {
        Path skills = root.resolve("skills");
        skills(skills, place);
        if (!Files.isDirectory(skills) && !manifest.has("skills") && !declared.has("skills")) {
          skill(root, place);
        }
        if (!replacing.has("commands")) {
          commands(root.resolve("commands"), place);
        }
        if (!replacing.has("agents")) {
          agents(root.resolve("agents"), place);
        }
      }
      for (JsonNode source : List.of(manifest, declared)) {
        for (Path folder : inside(root, source.path("skills"))) {
          if (Files.isRegularFile(folder.resolve("SKILL.md"))) {
            skill(folder, place);
          } else {
            skills(folder, place);
          }
        }
        JsonNode commands = source.path("commands");
        if (commands.isObject()) {
          // A command written out in the manifest has no file, and so nothing to show.
          commands
              .fields()
              .forEachRemaining(
                  c ->
                      inside(root, c.getValue().path("source"))
                          .forEach(file -> addFile(Kind.COMMAND, file, c.getKey(), place)));
        } else {
          for (Path path : inside(root, commands)) {
            if (Files.isDirectory(path)) {
              commands(path, place);
            } else {
              addFile(Kind.COMMAND, path, stem(path), place);
            }
          }
        }
        for (Path file : inside(root, source.path("agents"))) {
          if (Files.isRegularFile(file)) {
            agent(file, "", place);
          }
        }
      }
    }

    private void commands(Path folder, Place place) {
      markdown(folder, (file, inside) -> add(Kind.COMMAND, file, inside.replace('/', ':'), place));
    }

    /** A plugin's subfolders are part of a subagent's name; a person's and a project's are not. */
    private void agents(Path folder, Place place) {
      markdown(
          folder, (file, inside) -> agent(file, inside.substring(0, inside.lastIndexOf('/') + 1).replace('/', ':'), place));
    }

    private void skills(Path folder, Place place) {
      list(folder).forEach(skill -> skill(skill, place));
    }

    private void skill(Path folder, Place place) {
      Path file = folder.resolve("SKILL.md");
      if (!Files.isRegularFile(file)) {
        return;
      }
      Frontmatter matter = Frontmatter.of(text(file));
      String named = matter.name() == null ? null : place.name(matter.name());
      String folderName = place.name(folder.getFileName().toString());
      // In a plugin the frontmatter's name takes the folder's place; elsewhere both call the skill.
      String name = place.plugin() != null && named != null ? named : folderName;
      String other = name.equals(folderName) ? named : folderName;
      put(Kind.SKILL, file, name, name.equals(other) ? null : other, matter, place, null);
    }

    private void agent(Path file, String prefix, Place place) {
      Frontmatter matter = Frontmatter.of(text(file));
      String name = matter.name() == null ? stem(file) : matter.name();
      put(Kind.AGENT, file, place.name(prefix + name), null, matter, place, null);
    }

    private void addFile(Kind kind, Path file, String name, Place place) {
      if (Files.isRegularFile(file)) {
        add(kind, file, name, place);
      }
    }

    private void add(Kind kind, Path file, String name, Place place) {
      put(kind, file, place.name(name), null, Frontmatter.of(text(file)), place, null);
    }

    /** Lists a file, unless it is not to be shown. */
    private boolean put(
        Kind kind, Path file, String name, String other, Frontmatter matter, Place place, Path importedBy) {
      if (place.scope() == Scope.PROJECT && !showable(file, place.project())) {
        return false;
      }
      String id = ExtensionItem.id(kind, file);
      items.putIfAbsent(
          id,
          new ExtensionItem(
              id,
              kind,
              name,
              other,
              matter.description(),
              file,
              place.scope(),
              place.project(),
              place.plugin(),
              kind == Kind.RULE ? matter.paths() : List.of(),
              importedBy));
      return true;
    }

    /**
     * A repository comes from others, and an import or a link in it can name any file of this
     * machine, such as a key. Outside the repository only Markdown is taken for instructions.
     */
    private static boolean showable(Path file, Path project) {
      try {
        Path real = file.toRealPath();
        return real.startsWith(project.toRealPath()) || real.toString().endsWith(".md");
      } catch (IOException e) {
        return false;
      }
    }

    /** Instruction files that are there, and the files they import. */
    private void instructions(List<Path> files, Place place, Path base) {
      record Found(Path file, Path importedBy, int hops) {}
      Deque<Found> left = new ArrayDeque<>();
      files.forEach(file -> left.add(new Found(file, null, 0)));
      while (!left.isEmpty()) {
        Found found = left.remove();
        if (!Files.isRegularFile(found.file()) || !loaded.add(found.file())) {
          continue;
        }
        String text = text(found.file());
        boolean listed =
            put(
                Kind.INSTRUCTIONS,
                found.file(),
                shown(found.file(), base),
                null,
                Frontmatter.of(text),
                place,
                found.importedBy());
        if (listed && found.hops() < MOST_HOPS) {
          for (Path imported : imports(text, found.file())) {
            left.add(new Found(imported, found.file(), found.hops() + 1));
          }
        }
      }
    }

    private List<Path> imports(String text, Path from) {
      List<Path> imports = new ArrayList<>();
      Matcher matcher = IMPORT.matcher(CODE.matcher(text).replaceAll(" "));
      while (matcher.find()) {
        String written = matcher.group(1).replace("\\ ", " ");
        Path file = imported(written, from);
        if (file == null || !Files.isRegularFile(file)) {
          file = imported(written.replaceFirst("[.,;:!?)\\]]+$", ""), from); // the sentence's, not the path's
        }
        if (file != null && Files.isRegularFile(file)) {
          imports.add(file);
        }
      }
      return imports;
    }

    private Path imported(String written, Path from) {
      Path path = path(written.startsWith("~/") ? home + written.substring(1) : written);
      return path == null ? null : from.resolveSibling(path).normalize();
    }

    private String shown(Path file, Path base) {
      if (file.startsWith(base)) {
        return base.relativize(file).toString();
      }
      return file.startsWith(home) ? "~/" + home.relativize(file) : file.toString();
    }

    // ---- reading, and counting what cannot be read --------------------------------------------

    /** Every Markdown file below a folder, with its path inside it without the extension. */
    private void markdown(Path folder, BiConsumer<Path, String> found) {
      markdown(folder, "", new HashSet<>(), found);
    }

    private void markdown(Path folder, String prefix, Set<Path> above, BiConsumer<Path, String> found) {
      List<Path> entries = list(folder);
      if (entries.isEmpty()) {
        return;
      }
      Path real;
      try {
        real = folder.toRealPath();
      } catch (IOException e) {
        unreadable++;
        return;
      }
      if (!above.add(real)) {
        return; // a link back to a folder this one is in
      }
      for (Path entry : entries) {
        String name = entry.getFileName().toString();
        if (Files.isDirectory(entry)) {
          markdown(entry, prefix + name + "/", above, found);
        } else if (name.endsWith(".md") && Files.isRegularFile(entry)) {
          found.accept(entry, prefix + stem(entry));
        }
      }
      above.remove(real);
    }

    private List<Path> list(Path folder) {
      if (!Files.isDirectory(folder)) {
        return List.of();
      }
      try (Stream<Path> entries = Files.list(folder)) {
        return entries.sorted().toList();
      } catch (IOException | java.io.UncheckedIOException e) {
        unreadable++;
        return List.of();
      }
    }

    private String text(Path file) {
      try (InputStream in = Files.newInputStream(file)) {
        return new String(in.readNBytes(MOST_BYTES), StandardCharsets.UTF_8);
      } catch (IOException e) {
        unreadable++;
        return "";
      }
    }

    private JsonNode json(Path file) {
      if (Files.isRegularFile(file)) {
        try {
          return JSON.readTree(Files.readAllBytes(file));
        } catch (IOException e) {
          unreadable++;
        }
      }
      return JSON.missingNode();
    }

    /** The paths a manifest names, one or several, that stay inside the plugin. */
    private static List<Path> inside(Path root, JsonNode node) {
      List<Path> paths = new ArrayList<>();
      for (JsonNode value : node.isArray() ? node : List.of(node)) {
        Path path = value.isTextual() ? path(value.asText()) : null;
        if (path != null && root.resolve(path).normalize().startsWith(root)) {
          paths.add(root.resolve(path).normalize());
        }
      }
      return paths;
    }

    private static Path path(String written) {
      try {
        return written.isBlank() ? null : Path.of(written).normalize();
      } catch (InvalidPathException e) {
        return null;
      }
    }

    private static boolean sameFolder(Path a, Path b) {
      try {
        return Files.isSameFile(a, b);
      } catch (IOException e) {
        return false;
      }
    }

    private static String stem(Path file) {
      return file.getFileName().toString().replaceFirst("\\.md$", "");
    }
  }

  private record Place(Scope scope, Path project, Plugin plugin) {
    /** A plugin's name goes before its items' names, unless it is there already. */
    String name(String own) {
      return plugin == null || own.startsWith(plugin.name() + ":") ? own : plugin.name() + ":" + own;
    }
  }
}
