package dev.ccrec.optimize;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ArrayNode;
import com.fasterxml.jackson.databind.node.ObjectNode;
import dev.ccrec.extensions.ExtensionInventory;
import dev.ccrec.extensions.ExtensionItem;
import dev.ccrec.extensions.ExtensionItem.Kind;
import dev.ccrec.extensions.ExtensionItem.Scope;
import dev.ccrec.extensions.ExtensionReport.Places;
import java.io.IOException;
import java.io.InputStream;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.InvalidPathException;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Collection;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.TreeMap;

/**
 * How Claude Code is set up on this machine: what a proposal is compared with, so that nothing is
 * proposed that is there already. It only reads.
 *
 * <p>Of an MCP server it keeps the name and where it runs, never its arguments, environment or
 * headers: that is where its credentials are. Every other text is masked.
 *
 * @param known false when the recordings are another person's, and nothing here is theirs
 * @param instructions the text of the instruction files, kept for comparing and not given out
 * @param unreadable how many files were there and could not be read
 */
record SetupSnapshot(
    boolean known,
    List<ExtensionItem> items,
    Map<Path, String> instructions,
    List<Hook> hooks,
    List<Permission> permissions,
    List<McpServer> mcpServers,
    int unreadable) {

  /** @param project null for the person's own settings */
  record Hook(String event, String matcher, String command, Path source, Path project) {}

  /** @param list {@code allow}, {@code ask} or {@code deny} */
  record Permission(String list, String rule, Path source, Path project) {}

  /**
   * @param calledAs what its tools' names have between {@code mcp__} and the next {@code __}
   * @param scope {@code user}, {@code local}, {@code project} or {@code plugin}
   * @param runs the program or the host, without arguments
   */
  record McpServer(String name, String calledAs, String scope, String transport, String runs, Path source, Path project) {}

  private static final ObjectMapper JSON = new ObjectMapper();
  private static final int MOST_TEXT = 1 << 20;
  /** Claude Code keeps much else in {@code .claude.json}. */
  private static final int MOST_SETTINGS = 32 << 20;
  private static final int LISTED = 80;

  static SetupSnapshot unknown() {
    return new SetupSnapshot(false, List.of(), Map.of(), List.of(), List.of(), List.of(), 0);
  }

  /** @param folders where the sessions looked at ran; one that is gone is passed over */
  static SetupSnapshot read(Places places, Collection<Path> folders) {
    return new Reader(places).read(folders);
  }

  private static final class Reader {
    private final Places places;
    private final List<Hook> hooks = new ArrayList<>();
    private final List<Permission> permissions = new ArrayList<>();
    private final List<McpServer> servers = new ArrayList<>();
    private int unreadable;

    Reader(Places places) {
      this.places = places;
    }

    SetupSnapshot read(Collection<Path> folders) {
      ExtensionInventory inventory = ExtensionInventory.collect(places.config(), places.home(), folders);
      unreadable = inventory.unreadable();
      Map<Path, String> instructions = new TreeMap<>();
      for (ExtensionItem item : inventory.items()) {
        if (item.kind() == Kind.INSTRUCTIONS || item.kind() == Kind.RULE) {
          bytes(item.file(), MOST_TEXT).ifPresent(text -> instructions.put(item.file(), new String(text, StandardCharsets.UTF_8)));
        }
      }

      settings(places.managed().resolve("managed-settings.json"), null);
      Path own = places.config().resolve("settings.json");
      JsonNode personal = settings(own, null);
      Set<Path> projects = new LinkedHashSet<>();
      folders.stream().filter(Files::isDirectory).map(ExtensionInventory::projectOf).forEach(projects::add);
      for (Path project : projects) {
        for (String name : List.of("settings.json", "settings.local.json")) {
          Path file = project.resolve(".claude").resolve(name);
          if (!file.equals(own)) {
            settings(file, project);
          }
        }
        Path file = project.resolve(".mcp.json");
        servers(json(file).path("mcpServers"), "project", "", file, project);
      }
      claudeJson(projects);
      plugins(personal.path("enabledPlugins"));
      return new SetupSnapshot(
          true, inventory.items(), instructions, List.copyOf(hooks), List.copyOf(permissions), List.copyOf(servers), unreadable);
    }

    private JsonNode settings(Path file, Path project) {
      JsonNode settings = json(file);
      settings
          .path("hooks")
          .fields()
          .forEachRemaining(
              event -> {
                for (JsonNode group : event.getValue()) {
                  for (JsonNode hook : group.path("hooks")) {
                    String command = hook.path("command").asText(hook.path("type").asText(""));
                    hooks.add(new Hook(event.getKey(), group.path("matcher").asText(""), Masking.mask(command), file, project));
                  }
                }
              });
      for (String list : List.of("allow", "ask", "deny")) {
        for (JsonNode rule : settings.path("permissions").path(list)) {
          permissions.add(new Permission(list, Masking.mask(rule.asText()), file, project));
        }
      }
      return settings;
    }

    /** The servers {@code claude mcp add} wrote: for the person, or for the person in one project. */
    private void claudeJson(Set<Path> projects) {
      // In the home folder, or in the folder of CLAUDE_CONFIG_DIR when that is set to another one.
      boolean moved = !places.config().equals(places.home().resolve(".claude"));
      Path file = (moved ? places.config() : places.home()).resolve(".claude.json");
      JsonNode all = json(file);
      servers(all.path("mcpServers"), "user", "", file, null);
      for (Path project : projects) {
        servers(all.path("projects").path(project.toString()).path("mcpServers"), "local", "", file, project);
      }
    }

    private void plugins(JsonNode enabled) {
      json(places.config().resolve("plugins").resolve("installed_plugins.json"))
          .path("plugins")
          .fields()
          .forEachRemaining(
              plugin -> {
                if (!enabled.path(plugin.getKey()).asBoolean(false)) {
                  return; // turned off, or only on in a project
                }
                for (JsonNode install : plugin.getValue()) {
                  Path root = path(install.path("installPath").asText(""));
                  if (root == null || !root.isAbsolute()) {
                    continue;
                  }
                  String prefix = "plugin_" + plugin.getKey().replaceFirst("@[^@]*$", "") + "_";
                  Path manifest = root.resolve(".claude-plugin").resolve("plugin.json");
                  servers(json(manifest).path("mcpServers"), "plugin", prefix, manifest, null);
                  Path file = root.resolve(".mcp.json");
                  JsonNode own = json(file);
                  servers(own.has("mcpServers") ? own.path("mcpServers") : own, "plugin", prefix, file, null);
                  break;
                }
              });
    }

    private void servers(JsonNode node, String scope, String prefix, Path source, Path project) {
      if (!node.isObject()) {
        return;
      }
      node.fields()
          .forEachRemaining(
              entry -> {
                JsonNode server = entry.getValue();
                String url = server.path("url").asText("");
                String command = server.path("command").asText("");
                if (url.isEmpty() && command.isEmpty()) {
                  return;
                }
                servers.add(
                    new McpServer(
                        Masking.mask(entry.getKey()),
                        (prefix + entry.getKey()).replaceAll("[^A-Za-z0-9_-]", "_"),
                        scope,
                        server.path("type").asText(url.isEmpty() ? "stdio" : "http"),
                        url.isEmpty() ? Masking.mask(command.strip().split("\\s+")[0].replaceFirst("^.*/", "")) : host(url),
                        source,
                        project));
              });
    }

    private static String host(String url) {
      try {
        String host = URI.create(url).getHost();
        return host == null ? "" : host;
      } catch (IllegalArgumentException e) {
        return "";
      }
    }

    private JsonNode json(Path file) {
      Optional<byte[]> bytes = bytes(file, MOST_SETTINGS);
      if (bytes.isPresent()) {
        try {
          JsonNode node = JSON.readTree(bytes.get());
          return node == null ? JSON.missingNode() : node;
        } catch (IOException e) {
          unreadable++;
        }
      }
      return JSON.missingNode();
    }

    private Optional<byte[]> bytes(Path file, int most) {
      // Neither a folder nor a pipe, which a link in a repository can lead to.
      if (!Files.isRegularFile(file)) {
        return Optional.empty();
      }
      try (InputStream in = Files.newInputStream(file)) {
        return Optional.of(in.readNBytes(most));
      } catch (IOException e) {
        unreadable++;
        return Optional.empty();
      }
    }

    private static Path path(String written) {
      try {
        return written.isBlank() ? null : Path.of(written);
      } catch (InvalidPathException e) {
        return null;
      }
    }
  }

  // ---- asking it ------------------------------------------------------------------------------

  List<ExtensionItem> items(Kind kind) {
    return items.stream().filter(item -> item.kind() == kind).toList();
  }

  /** Whether a project's sessions have it: what is the person's own is there everywhere. */
  static boolean reaches(Path setFor, Path project) {
    return setFor == null || setFor.equals(project);
  }

  /** The instruction files read in a project, the person's own included, whose text has a word. */
  Optional<Path> mentions(String word, Path project) {
    return items.stream()
        .filter(item -> item.kind() == Kind.INSTRUCTIONS || item.kind() == Kind.RULE)
        .filter(item -> item.scope() != Scope.PLUGIN && reaches(item.project(), project))
        .map(ExtensionItem::file)
        .filter(file -> instructions.getOrDefault(file, "").contains(word))
        .findFirst();
  }

  /** The rule of a list that covers another rule, as far as their text tells. */
  Optional<Permission> covering(String list, String rule, Path project) {
    String wanted = prefix(rule);
    return permissions.stream()
        .filter(permission -> permission.list().equals(list) && reaches(permission.project(), project))
        .filter(
            permission -> {
              String has = prefix(permission.rule());
              String tool = rule.replaceFirst("\\(.*", "");
              return permission.rule().equals(rule)
                  || permission.rule().equals(tool)
                  || has.equals(tool + "(")
                  || permission.rule().matches("(?s).*[:\\s]\\*\\)") && (wanted.equals(has) || wanted.startsWith(has + " "));
            })
        .findFirst();
  }

  private static String prefix(String rule) {
    return rule.replaceFirst("[:\\s]?\\*?\\)$", "");
  }

  // ---- giving it out --------------------------------------------------------------------------

  ObjectNode json() {
    ObjectNode node = JSON.createObjectNode();
    node.put("known", known);
    if (!known) {
      return node;
    }
    node.put("unreadable", unreadable);
    items(node, "instructions", Kind.INSTRUCTIONS);
    items(node, "rules", Kind.RULE);
    items(node, "skills", Kind.SKILL);
    items(node, "commands", Kind.COMMAND);
    items(node, "agents", Kind.AGENT);
    ArrayNode hooksNode = node.putArray("hooks");
    for (Hook hook : hooks) {
      hooksNode
          .addObject()
          .put("event", hook.event())
          .put("matcher", hook.matcher())
          .put("command", Masking.quote(hook.command(), 200))
          .put("source", hook.source().toString());
    }
    ObjectNode lists = node.putObject("permissions");
    for (String list : List.of("allow", "ask", "deny")) {
      ArrayNode rules = lists.putArray(list);
      permissions.stream()
          .filter(permission -> permission.list().equals(list))
          .limit(LISTED)
          .forEach(
              permission ->
                  rules.addObject().put("rule", Masking.quote(permission.rule(), 160)).put("source", permission.source().toString()));
    }
    ArrayNode serversNode = node.putArray("mcpServers");
    for (McpServer server : mcpServers) {
      serversNode
          .addObject()
          .put("name", server.name())
          .put("scope", server.scope())
          .put("transport", server.transport())
          .put("runs", server.runs())
          .put("source", server.source().toString());
    }
    return node;
  }

  /** A plugin's items are not the person's to rewrite: counted, and only named. */
  private void items(ObjectNode node, String field, Kind kind) {
    ArrayNode array = node.putArray(field);
    List<String> ofPlugins = new ArrayList<>();
    for (ExtensionItem item : items(kind)) {
      if (item.scope() == Scope.PLUGIN) {
        ofPlugins.add(item.name());
        continue;
      }
      if (array.size() >= LISTED) {
        continue;
      }
      ObjectNode one = array.addObject();
      one.put("name", item.name());
      one.put("scope", item.scope().name().toLowerCase(Locale.ROOT));
      one.put("path", item.file().toString());
      if (!item.description().isEmpty()) {
        one.put("description", Masking.quote(item.description(), 160));
      }
      if (!item.paths().isEmpty()) {
        item.paths().forEach(one.putArray("paths")::add);
      }
      if (kind == Kind.INSTRUCTIONS) {
        ArrayNode headings = one.putArray("headings");
        instructions
            .getOrDefault(item.file(), "")
            .lines()
            .filter(line -> line.matches("#{1,3}\\s+\\S.*"))
            .limit(20)
            .forEach(line -> headings.add(Masking.quote(line, 80)));
      }
    }
    if (!ofPlugins.isEmpty()) {
      ArrayNode names = node.putArray(field + "OfPlugins");
      ofPlugins.stream().limit(LISTED).forEach(names::add);
    }
  }
}
