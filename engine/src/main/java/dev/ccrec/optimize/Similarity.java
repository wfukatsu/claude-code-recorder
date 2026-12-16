package dev.ccrec.optimize;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.function.Function;
import java.util.regex.Pattern;

/** Tells texts that say much the same, in any language: by the runs of three characters they share. */
final class Similarity {

  /** What differs between two requests for the same thing: addresses, paths, numbers, ids. */
  private static final Pattern PARTICULARS =
      Pattern.compile("https?://\\S+|(?:~|\\.{1,2})?/[\\w.@/-]+|\\b[\\w-]+\\.[a-z]{1,5}\\b|#?\\b[0-9a-f]{7,}\\b|[#!]?\\d+");

  private static final double ALIKE = 0.5;
  private static final int COMPARED = 5;

  private Similarity() {}

  static String normalized(String text) {
    return PARTICULARS.matcher(text.toLowerCase(Locale.ROOT)).replaceAll(" ").replaceAll("[\\p{P}\\p{S}\\s]+", " ").strip();
  }

  static Set<String> grams(String text) {
    String normal = normalized(text);
    Set<String> grams = new HashSet<>();
    for (int i = 0; i + 3 <= normal.length(); i++) {
      grams.add(normal.substring(i, i + 3));
    }
    if (grams.isEmpty() && !normal.isEmpty()) {
      grams.add(normal);
    }
    return grams;
  }

  /** The share of both that is in both. */
  static double alike(Set<String> a, Set<String> b) {
    if (a.isEmpty() || b.isEmpty()) {
      return 0;
    }
    int common = common(a, b);
    return (double) common / (a.size() + b.size() - common);
  }

  static boolean alike(String a, String b) {
    return alike(grams(a), grams(b)) >= ALIKE;
  }

  /** The share of the smaller that is in the larger: whether one is about what the other says. */
  static double within(Set<String> a, Set<String> b) {
    return a.isEmpty() || b.isEmpty() ? 0 : (double) common(a, b) / Math.min(a.size(), b.size());
  }

  private static int common(Set<String> a, Set<String> b) {
    Set<String> smaller = a.size() <= b.size() ? a : b;
    Set<String> larger = smaller == a ? b : a;
    int common = 0;
    for (String gram : smaller) {
      common += larger.contains(gram) ? 1 : 0;
    }
    return common;
  }

  /** Items in groups of those that read alike, in the order they were met. */
  static <T> List<List<T>> groups(List<T> items, Function<T, String> text) {
    List<List<T>> groups = new ArrayList<>();
    // What has been compared with: each text's size and group, and the texts each run is in. Only
    // those that share a run are looked at, which keeps thousands of texts quick.
    List<int[]> compared = new ArrayList<>();
    Map<String, List<Integer>> having = new HashMap<>();
    for (T item : items) {
      Set<String> grams = grams(text.apply(item));
      Map<Integer, Integer> common = new HashMap<>();
      for (String gram : grams) {
        for (int other : having.getOrDefault(gram, List.of())) {
          common.merge(other, 1, Integer::sum);
        }
      }
      int group = -1;
      double most = ALIKE;
      for (Map.Entry<Integer, Integer> entry : common.entrySet()) {
        int[] other = compared.get(entry.getKey());
        double alike = (double) entry.getValue() / (grams.size() + other[0] - entry.getValue());
        if (alike > most || alike == most && (group < 0 || other[1] < group)) {
          most = alike;
          group = other[1];
        }
      }
      if (group < 0) {
        group = groups.size();
        groups.add(new ArrayList<>());
      }
      groups.get(group).add(item);
      if (groups.get(group).size() <= COMPARED) {
        int index = compared.size();
        compared.add(new int[] {grams.size(), group});
        grams.forEach(gram -> having.computeIfAbsent(gram, g -> new ArrayList<>()).add(index));
      }
    }
    return groups;
  }
}
