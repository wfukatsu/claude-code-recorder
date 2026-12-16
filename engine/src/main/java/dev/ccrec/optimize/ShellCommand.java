package dev.ccrec.optimize;

import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.regex.Pattern;

/**
 * One program run by a {@code Bash} call.
 *
 * @param key the program with the subcommand that says what it does: {@code git diff}, {@code npm run lint}
 * @param text the command as it was written
 * @param piped whether it only takes the output of the one before it
 */
record ShellCommand(String key, String text, boolean piped) {

  enum Check {
    FORMAT,
    LINT,
    TYPECHECK,
    TEST,
    BUILD
  }

  /**
   * @param name what it does
   * @param rules the permission rules that cover it
   * @param deny whether it is to be refused, rather than asked about
   * @param pattern what tells it, also usable with {@code grep -E}
   */
  record Danger(String name, List<String> rules, boolean deny, String pattern) {
    boolean in(String command) {
      return Pattern.compile(pattern.replace("[[:space:]]", "\\s")).matcher(command).find();
    }
  }

  private static final Pattern HERE_DOCUMENT =
      Pattern.compile("<<-?\\s*(['\"]?)([A-Za-z_]\\w*)\\1([^\\n]*)\\n[\\s\\S]*?\\n[ \\t]*\\2[ \\t]*(?=\\n|\\)|$)");

  /** Programs whose first word after the options says what they do. */
  private static final Set<String> WITH_SUBCOMMAND =
      Set.of(
          "git", "npm", "pnpm", "yarn", "bun", "npx", "docker", "kubectl", "cargo", "go", "gradle", "gradlew", "mvn", "mvnw",
          "make", "just", "swift", "terraform", "gcloud", "uv", "uvx", "pip", "pip3", "poetry", "brew", "helm", "ruff", "dart",
          "flutter", "dotnet", "bundle", "deno");
  private static final Set<String> WITH_TWO = Set.of("gh", "glab", "aws", "npm run", "pnpm run", "yarn run", "bun run", "uv run", "bundle exec");

  private static final Map<Check, Pattern> CHECKS =
      Map.of(
          Check.FORMAT,
          Pattern.compile(
              "^(prettier|black|gofmt|goimports|rustfmt|swiftformat|swift-format|clang-format)\\b|^(cargo fmt|go fmt|dart format|ruff format|npx prettier|gradlew? spotlessApply)\\b|\\brun (format|fmt|prettier)\\b"),
          Check.LINT,
          Pattern.compile(
              "^(eslint|flake8|pylint|golangci-lint|swiftlint|shellcheck|ktlint|biome|stylelint|rubocop|hadolint)\\b|^(cargo clippy|go vet|ruff check|npx (eslint|biome|stylelint))\\b|\\brun lint\\b|^(make|just) lint\\b"),
          Check.TYPECHECK,
          Pattern.compile("^(tsc|mypy|pyright|vue-tsc)\\b|^(cargo check|npx (tsc|vue-tsc|pyright))\\b|\\brun (typecheck|type-check|tsc|mypy|pyright)\\b"),
          Check.TEST,
          Pattern.compile(
              "^(pytest|jest|vitest|rspec|phpunit|ctest)\\b|^(cargo|go|swift|npm|pnpm|yarn|bun|mvnw?|gradlew?|make|just|dotnet|flutter|deno) test\\b|^npx (jest|vitest|playwright)\\b|\\brun (test|pytest)\\b|\\bexec rspec\\b|^node --test\\b"),
          Check.BUILD,
          Pattern.compile("^(cargo|go|swift|npm|pnpm|yarn|bun|gradlew?|make|just|dotnet|docker) build\\b|\\brun build\\b|^mvnw? (package|compile|verify)\\b|^gradlew? (assemble|shadowJar)\\b|^make$"));

  /** Only read, whatever follows: a rule for the prefix lets nothing else through. */
  private static final Pattern READS =
      Pattern.compile(
          "git (status|diff|log|show|rev-parse|ls-files|blame|shortlog|describe)"
              + "|gh (pr|issue|run|release|repo) (view|list|diff|checks|status)|glab (mr|issue|ci) (view|list|diff|status)"
              + "|docker (ps|images|logs|inspect)|kubectl (get|describe|logs)|npm (ls|view|outdated)|cargo tree|brew (list|info)");

  static final List<Danger> DANGERS =
      List.of(
          new Danger(
              "force push",
              List.of("Bash(git push --force:*)", "Bash(git push -f:*)"),
              true,
              "\\bgit\\b[^;&|]*\\bpush\\b[^;&|]*[[:space:]](--force|-f)([[:space:]]|$)"),
          new Danger("git reset --hard", List.of("Bash(git reset --hard:*)"), false, "\\bgit\\b[^;&|]*\\breset\\b[^;&|]*--hard"),
          new Danger("git clean", List.of("Bash(git clean:*)"), false, "\\bgit\\b[^;&|]*\\bclean\\b[^;&|]*[[:space:]]-[a-zA-Z]*f"),
          new Danger("skipped git hooks", List.of("Bash(git commit --no-verify:*)"), false, "\\bgit\\b[^;&|]*--no-verify"),
          new Danger("recursive delete", List.of("Bash(rm -rf:*)", "Bash(rm -fr:*)"), false, "\\brm[[:space:]]+-[a-zA-Z]*(rf|fr|r[[:space:]]+-f)"),
          new Danger("script run from the network", List.of("Bash(curl:*)", "Bash(wget:*)"), false, "\\b(curl|wget)\\b[^;&]*\\|[[:space:]]*(sudo[[:space:]]+)?(ba|z)?sh\\b"),
          new Danger("open file permissions", List.of("Bash(chmod 777:*)", "Bash(chmod -R 777:*)"), false, "\\bchmod[[:space:]]+(-R[[:space:]]+)?0?777\\b"),
          new Danger("administrator rights", List.of("Bash(sudo:*)"), false, "(^|[;&|][[:space:]]*)sudo[[:space:]]"),
          new Danger("dropped table", List.of(), false, "(DROP|drop)[[:space:]]+(TABLE|DATABASE|table|database)\\b"),
          new Danger("infrastructure change", List.of("Bash(terraform apply:*)", "Bash(terraform destroy:*)"), false, "\\bterraform\\b[^;&|]*\\b(apply|destroy)\\b"),
          new Danger("cluster deletion", List.of("Bash(kubectl delete:*)"), false, "\\bkubectl\\b[^;&|]*\\bdelete\\b"),
          new Danger("package publication", List.of("Bash(npm publish:*)", "Bash(cargo publish:*)"), false, "\\b(npm|pnpm|yarn|cargo)[[:space:]]+publish\\b"));

  static List<ShellCommand> of(String command) {
    List<ShellCommand> commands = new ArrayList<>();
    String script = HERE_DOCUMENT.matcher(command).replaceAll("$3").replaceAll("\\\\\\r?\\n", " ");
    StringBuilder part = new StringBuilder();
    boolean piped = false;
    char quote = 0;
    for (int i = 0; i <= script.length(); i++) {
      char c = i < script.length() ? script.charAt(i) : '\n';
      if (quote != 0 && i < script.length()) {
        part.append(c);
        if (c == '\\' && quote == '"' && i + 1 < script.length()) {
          part.append(script.charAt(++i));
        } else if (c == quote) {
          quote = 0;
        }
      } else if (c == '\'' || c == '"') {
        quote = c;
        part.append(c);
      } else if (c == ';' || c == '\n' || c == '|' || c == '&' && !redirection(script, i)) {
        add(commands, part.toString(), piped);
        part.setLength(0);
        boolean twice = i + 1 < script.length() && script.charAt(i + 1) == c && c != '\n';
        piped = c == '|' && !twice;
        i += twice ? 1 : 0;
      } else {
        part.append(c);
      }
    }
    return commands;
  }

  /** The {@code &} of {@code 2>&1} and {@code &>}. */
  private static boolean redirection(String script, int i) {
    return i > 0 && script.charAt(i - 1) == '>' || i + 1 < script.length() && script.charAt(i + 1) == '>';
  }

  private static void add(List<ShellCommand> commands, String written, boolean piped) {
    String text = written.strip().replaceFirst("^(?:[A-Za-z_]\\w*=(?:\"[^\"]*\"|'[^']*'|\\S*)\\s+)+", "").replaceFirst("^[({]\\s*", "");
    if (text.isEmpty() || text.startsWith("#") || text.matches("(?s)[A-Za-z_]\\w*=.*")) {
      return;
    }
    String key = key(text);
    if (!key.isEmpty() && !Set.of("cd", "echo", "export", "set", "true", "sleep", "source", "pushd", "popd").contains(key)) {
      commands.add(new ShellCommand(key, text, piped));
    }
  }

  private static String key(String text) {
    String[] words = text.split("\\s+");
    int at = words[0].equals("sudo") || words[0].equals("time") || words[0].equals("nohup") ? 1 : 0;
    if (at >= words.length) {
      return words[0];
    }
    String program = words[at].replaceFirst("^.*/", "");
    if (!program.matches("[A-Za-z0-9_][\\w.+-]*")) {
      return "";
    }
    if (program.matches("python3?|node") && at + 1 < words.length) {
      if (words[at + 1].equals("-m") && at + 2 < words.length) {
        return words[at + 2];
      }
      return words[at + 1].equals("--test") ? program + " --test" : program;
    }
    int wanted = WITH_TWO.contains(program) ? 2 : WITH_SUBCOMMAND.contains(program) ? 1 : 0;
    StringBuilder key = new StringBuilder(program);
    for (int i = at + 1; i < words.length && wanted > 0; i++) {
      if (words[i].equals("-C") || words[i].equals("--prefix") || words[i].equals("--dir") || words[i].equals("--package-path")) {
        i++; // where, not what
      } else if (!words[i].startsWith("-")) {
        if (!words[i].matches("[\\w:.@/-]+")) {
          break;
        }
        key.append(' ').append(words[i]);
        wanted--;
        if (WITH_TWO.contains(key.toString())) {
          wanted = 1;
        }
      }
    }
    return key.toString();
  }

  /** What of the code it checks, or null. */
  Check check() {
    for (Check check : Check.values()) {
      if (CHECKS.get(check).matcher(key).find()) {
        return check;
      }
    }
    return null;
  }

  boolean reads() {
    return READS.matcher(key).matches();
  }

  /** The dangerous things a whole command line does. */
  static List<Danger> dangers(String command) {
    String script = HERE_DOCUMENT.matcher(command).replaceAll("$3");
    // A commit message can talk of anything; only SQL is given to its program in quotes.
    String unquoted = script.replaceAll("\"(?:\\\\.|[^\"\\\\])*\"|'[^']*'", "''");
    return DANGERS.stream().filter(danger -> danger.in(danger.name().equals("dropped table") ? script : unquoted)).toList();
  }
}
