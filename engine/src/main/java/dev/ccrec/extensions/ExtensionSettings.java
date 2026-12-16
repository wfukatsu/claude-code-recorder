package dev.ccrec.extensions;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Collection;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.stream.Stream;

/**
 * Claude Code's settings files, as far as they turn extensions on and off. What an organization sends
 * from its server, or sets by device management, is not in a file and not known here.
 */
final class ExtensionSettings {

  private static final ObjectMapper JSON = new ObjectMapper();

  /** One file; {@code values} is null when it is there and could not be read. */
  private record Layer(JsonNode values) {}

  /** {@code value} is null when no file has the key; {@code open} when a file that may have it cannot be read. */
  record Found(String value, boolean open) {}

  private final List<Layer> managed;
  private final List<Layer> user;
  private final Map<Path, List<Layer>> projects;

  private ExtensionSettings(List<Layer> managed, List<Layer> user, Map<Path, List<Layer>> projects) {
    this.managed = managed;
    this.user = user;
    this.projects = projects;
  }

  /** Where an organization's settings file is on this system. */
  static Path managedFolder() {
    String system = System.getProperty("os.name", "").toLowerCase(java.util.Locale.ROOT);
    if (system.contains("mac")) {
      return Path.of("/Library/Application Support/ClaudeCode");
    }
    return Path.of(system.contains("win") ? "C:\\Program Files\\ClaudeCode" : "/etc/claude-code");
  }

  static ExtensionSettings read(Path config, Path managedFolder, Collection<Path> projects) {
    List<Layer> managed = new ArrayList<>();
    Path parts = managedFolder.resolve("managed-settings.d");
    if (Files.isDirectory(parts)) {
      try (Stream<Path> files = Files.list(parts)) {
        // The later of two parts wins, and any part over the main file.
        files
            .filter(file -> file.toString().endsWith(".json"))
            .sorted(Comparator.reverseOrder())
            .forEach(file -> layer(file, managed));
      } catch (IOException | java.io.UncheckedIOException e) {
        managed.add(new Layer(null));
      }
    }
    layer(managedFolder.resolve("managed-settings.json"), managed);
    List<Layer> user = new ArrayList<>();
    layer(config.resolve("settings.json"), user);
    Map<Path, List<Layer>> byProject = new LinkedHashMap<>();
    for (Path project : projects) {
      List<Layer> own = new ArrayList<>();
      layer(project.resolve(".claude").resolve("settings.local.json"), own);
      layer(project.resolve(".claude").resolve("settings.json"), own);
      if (!own.isEmpty()) {
        byProject.put(project, own);
      }
    }
    return new ExtensionSettings(managed, user, byProject);
  }

  private static void layer(Path file, List<Layer> layers) {
    if (Files.exists(file)) {
      try {
        JsonNode values = JSON.readTree(Files.readAllBytes(file));
        layers.add(new Layer(values.isObject() ? values : null));
      } catch (IOException e) {
        layers.add(new Layer(null));
      }
    }
  }

  /** The projects with settings of their own. */
  Collection<Path> projects() {
    return projects.keySet();
  }

  /** The value of {@code key.name} in the first file that has it: managed, local, project, user. */
  Found first(String key, String name, Path project) {
    for (Layer layer : layers(project)) {
      if (layer.values() == null) {
        return new Found(null, true);
      }
      JsonNode value = layer.values().path(key).path(name);
      if (!value.isMissingNode() && !value.isNull()) {
        return new Found(value.asText(), false);
      }
    }
    return new Found(null, false);
  }

  /** A list, which every file adds to. */
  List<String> all(Path project, String... path) {
    List<String> values = new ArrayList<>();
    for (Layer layer : layers(project)) {
      JsonNode node = layer.values() == null ? JSON.missingNode() : layer.values();
      for (String step : path) {
        node = node.path(step);
      }
      node.forEach(value -> values.add(value.asText()));
    }
    return values;
  }

  boolean unreadable(Path project) {
    return layers(project).stream().anyMatch(layer -> layer.values() == null);
  }

  private List<Layer> layers(Path project) {
    List<Layer> layers = new ArrayList<>(managed);
    layers.addAll(project == null ? List.of() : projects.getOrDefault(project, List.of()));
    layers.addAll(user);
    return layers;
  }
}
