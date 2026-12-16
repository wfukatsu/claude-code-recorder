package dev.ccrec.optimize;

import dev.ccrec.cli.PromptCoachAnalyzer;
import dev.ccrec.redact.Redactor;
import java.util.regex.Pattern;

/**
 * What every text passes through before it leaves the analysis. The recordings were masked when they
 * were stored, but they can be older than a rule, or recorded with masking off.
 */
final class Masking {

  private static final Redactor REDACTOR = Redactor.standard();

  /** Secrets told by the option or the field they are given to, which a command line shows in clear. */
  private static final Pattern GIVEN =
      Pattern.compile(
          "(?i)((?:--?(?:password|passwd|token|secret|api[-_]?key|access[-_]?key)(?:=|\\s+)"
              + "|\\b(?:x-api-key|api[-_]?key|password|secret|access_token|client_secret)[\"']?\\s*[:=]\\s*)[\"']?)"
              + "(?![\\[$<{])[^\\s\"'&]{6,}");

  private Masking() {}

  static String mask(String text) {
    if (text == null) {
      return "";
    }
    return PromptCoachAnalyzer.maskSecrets(GIVEN.matcher(REDACTOR.redact(text)).replaceAll("$1****"));
  }

  /** Masked first, then cut: a secret cut in half is not recognized. */
  static String quote(String text, int most) {
    String masked = mask(text).strip().replaceAll("\\s+", " ");
    if (masked.length() <= most) {
      return masked;
    }
    int end = Character.isHighSurrogate(masked.charAt(most - 1)) ? most - 1 : most;
    return masked.substring(0, end) + "…";
  }
}
