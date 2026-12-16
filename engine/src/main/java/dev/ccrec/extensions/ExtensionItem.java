package dev.ccrec.extensions;

import dev.ccrec.content.ContentCodec;
import java.nio.file.Path;
import java.util.List;

/**
 * One installed extension of Claude Code: a file it reads.
 *
 * @param id stands for the kind and the path, and tells neither
 * @param name what it is called by: {@code plugin:name} for a plugin's, a path for instructions
 * @param otherName a second name that calls it too, or null: a skill answers to its folder's name and
 *     to the one in its frontmatter
 * @param file as found, before any link is resolved: two links to one skill are two skills
 * @param project the top of the repository, or the folder itself outside one; null unless the scope is
 *     {@link Scope#PROJECT}
 * @param plugin null unless the scope is {@link Scope#PLUGIN}
 * @param paths the files a rule applies to; empty for one that always applies, and for other kinds
 * @param importedBy the file whose {@code @path} led here, or null
 */
public record ExtensionItem(
    String id,
    Kind kind,
    String name,
    String otherName,
    String description,
    Path file,
    Scope scope,
    Path project,
    Plugin plugin,
    List<String> paths,
    Path importedBy) {

  public enum Kind {
    SKILL,
    COMMAND,
    RULE,
    INSTRUCTIONS,
    AGENT
  }

  public enum Scope {
    PERSONAL,
    PROJECT,
    PLUGIN
  }

  /**
   * @param id {@code name@marketplace}, the key settings turn it on and off by
   * @param name what its items' names start with; a manifest may give another than the id's
   * @param projects the projects it was installed for; empty when it was installed for the person
   */
  public record Plugin(String id, String name, String version, List<Path> projects) {}

  static String id(Kind kind, Path file) {
    return ContentCodec.hash(kind + "\n" + file).substring(0, 32);
  }
}
