package dev.ccrec.optimize;

import dev.ccrec.cli.PromptCoachAnalyzer;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Collection;
import java.util.Comparator;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.TreeSet;
import java.util.function.Function;
import java.util.stream.Collectors;

/**
 * What the detectors share: the turns of the period, what is set up now, and how often a thing must
 * have happened to count.
 *
 * @param leastSessions two, or one when a single session is all that is looked at
 */
record Evidence(List<Turn> turns, Turn.Totals totals, SetupSnapshot setup, Path config, int leastSessions) {

  static final int REPEATED = 3;
  static final java.util.regex.Pattern PICTURE = java.util.regex.Pattern.compile("(?i)\\.(png|jpe?g|gif|webp|pdf|mp4)$");

  /** The turns a person began with a request, not with a word to go on; nor those a program began. */
  List<Turn> requests() {
    return turns.stream().filter(turn -> turn.byPerson && !PromptCoachAnalyzer.isApproval(turn.prompt)).toList();
  }

  boolean repeated(Collection<Turn> found) {
    return repeated(found, REPEATED);
  }

  boolean repeated(Collection<Turn> found, int times) {
    return found.size() >= times && sessions(found) >= leastSessions;
  }

  static long sessions(Collection<Turn> turns) {
    return turns.stream().map(turn -> turn.session.sessionId()).distinct().count();
  }

  /** The one project all the turns are of, or null. */
  static Path project(Collection<Turn> turns) {
    Set<Path> projects = turns.stream().map(turn -> turn.project).filter(Objects::nonNull).collect(Collectors.toSet());
    return projects.size() == 1 && turns.stream().allMatch(turn -> turn.project != null) ? projects.iterator().next() : null;
  }

  static Map<Path, List<Turn>> byProject(Collection<Turn> turns) {
    Map<Path, List<Turn>> projects = new LinkedHashMap<>();
    for (Turn turn : turns) {
      if (turn.project != null) {
        projects.computeIfAbsent(turn.project, p -> new ArrayList<>()).add(turn);
      }
    }
    return projects;
  }

  /** The most frequent of some values, or null when there are none. */
  static <T> T most(Collection<T> values) {
    Map<T, Integer> counts = new LinkedHashMap<>();
    values.forEach(value -> counts.merge(value, 1, Integer::sum));
    return counts.entrySet().stream().max(Map.Entry.comparingByValue()).map(Map.Entry::getKey).orElse(null);
  }

  /** Turns under each thing found in them, a turn once for each. */
  static <K> Map<K, List<Turn>> under(Collection<Turn> turns, Function<Turn, Collection<K>> things) {
    Map<K, List<Turn>> found = new LinkedHashMap<>();
    for (Turn turn : turns) {
      for (K thing : new java.util.LinkedHashSet<>(things.apply(turn))) {
        found.computeIfAbsent(thing, t -> new ArrayList<>()).add(turn);
      }
    }
    return found;
  }

  static <K> List<Map.Entry<K, List<Turn>>> mostFirst(Map<K, List<Turn>> found) {
    return found.entrySet().stream()
        .sorted(Comparator.comparingInt((Map.Entry<K, List<Turn>> entry) -> entry.getValue().size()).reversed())
        .toList();
  }

  /** The folder of settings for a project, or the person's own. */
  Path folder(Path project) {
    return project == null ? config : project.resolve(".claude");
  }

  /**
   * A name for something from words many of its texts share; those in other scripts make no file
   * name, so it falls back on what was run.
   */
  static String name(Collection<String> texts, Collection<String> keys, String otherwise) {
    Map<String, Integer> words = new HashMap<>();
    for (String text : texts) {
      for (String word : new TreeSet<>(List.of(Similarity.normalized(text).split(" ")))) {
        if (word.matches("[a-z][a-z0-9-]{2,15}") && !COMMON.contains(word)) {
          words.merge(word, 1, Integer::sum);
        }
      }
    }
    List<String> named =
        words.entrySet().stream()
            .filter(entry -> entry.getValue() * 2 > texts.size())
            .sorted(Map.Entry.<String, Integer>comparingByValue().reversed().thenComparing(Map.Entry.comparingByKey()))
            .limit(3)
            .map(Map.Entry::getKey)
            .toList();
    String name = named.size() >= 2 ? String.join("-", named) : slug(String.join(" ", keys.stream().limit(2).toList()));
    return name.isEmpty() ? otherwise : name;
  }

  private static final Set<String> COMMON =
      Set.of("the", "and", "for", "with", "this", "that", "please", "from", "all", "can", "you", "are", "was", "not", "into", "then", "use");

  static String slug(String text) {
    String slug = text.toLowerCase(Locale.ROOT).replaceAll("bash\\(|\\)", "").replaceAll("[^a-z0-9]+", "-").replaceAll("^-+|-+$", "");
    return slug.length() <= 48 ? slug : slug.substring(0, 48).replaceAll("-+$", "");
  }

  /** A text as a YAML string on one line. */
  static String yaml(String text) {
    return "\"" + text.replace("\\", "\\\\").replace("\"", "\\\"").replaceAll("\\s+", " ") + "\"";
  }
}
