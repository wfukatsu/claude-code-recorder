package dev.ccrec.extensions;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.dataformat.yaml.YAMLFactory;
import java.io.IOException;
import java.util.ArrayList;
import java.util.List;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** The YAML between the {@code ---} lines at the top of a Markdown file; empty when it has none or it does not parse. */
record Frontmatter(String name, String description, List<String> paths) {

  private static final ObjectMapper YAML = new ObjectMapper(new YAMLFactory());
  private static final Pattern BLOCK =
      Pattern.compile("\\A\\uFEFF?---[ \\t]*\\r?\\n(.*?)^---[ \\t]*\\r?$", Pattern.DOTALL | Pattern.MULTILINE);
  private static final Frontmatter NONE = new Frontmatter(null, "", List.of());

  static Frontmatter of(String markdown) {
    Matcher block = BLOCK.matcher(markdown);
    if (!block.find()) {
      return NONE;
    }
    try {
      JsonNode yaml = YAML.readTree(block.group(1));
      String name = yaml.path("name").asText("").strip();
      return new Frontmatter(
          name.isEmpty() ? null : name, yaml.path("description").asText("").strip(), list(yaml.path("paths")));
    } catch (IOException | RuntimeException e) {
      return NONE; // Claude Code ignores it too
    }
  }

  /** A YAML list, or one string with commas. */
  private static List<String> list(JsonNode node) {
    List<String> values = new ArrayList<>();
    if (node.isArray()) {
      node.forEach(value -> values.add(value.asText()));
    } else {
      values.addAll(List.of(node.asText("").split(",")));
    }
    return values.stream().map(String::strip).filter(value -> !value.isEmpty()).toList();
  }
}
