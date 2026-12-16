package dev.ccrec.optimize;

import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ArrayNode;
import com.fasterxml.jackson.databind.node.ObjectNode;
import dev.ccrec.net.NetworkUse;
import dev.ccrec.optimize.Candidate.Action;
import dev.ccrec.optimize.SetupSnapshot.McpServer;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.TreeMap;

/** What can be allowed for good, what is to be asked about or refused, and which MCP servers to have. */
final class PermissionCandidates {

  private static final ObjectMapper JSON = new ObjectMapper();
  private static final String DOMAIN = "[A-Za-z0-9-]+(\\.[A-Za-z0-9-]+)+";
  private static final int OFTEN = 5;
  private static final int MOST_RULES = 15;
  private static final int MANY_CALLS = 15;
  private static final int MANY_FAILURES = 4;

  /** Programs that talk to a service Claude Code can also be connected to. */
  private static final Map<String, String> SERVICES =
      Map.of(
          "gh", "GitHub", "glab", "GitLab", "psql", "PostgreSQL", "mysql", "MySQL", "sqlite3", "SQLite", "aws", "AWS", "gcloud", "Google Cloud",
          "kubectl", "Kubernetes", "curl", "an HTTP API");

  private PermissionCandidates() {}

  static List<Candidate> of(Evidence evidence, boolean longPeriod) {
    List<Candidate> found = new ArrayList<>();
    allowed(evidence, found);
    restricted(evidence, found);
    services(evidence, found);
    if (evidence.setup().known() && longPeriod) {
      unusedServers(evidence, found);
    }
    return found;
  }

  private static void allowed(Evidence evidence, List<Candidate> found) {
    // What only reads is as safe in one project as in another; what runs a project's code is not.
    Map<String, List<Turn>> everywhere = new TreeMap<>(Evidence.under(evidence.turns(), turn -> harmless(turn, true)));
    for (Map.Entry<String, Turn.Count> host : evidence.totals().hosts.entrySet()) {
      String[] parts = host.getKey().split("\n", 2);
      if (parts[0].equals(NetworkUse.WEB) && parts[1].matches(DOMAIN) && host.getValue().calls >= OFTEN && host.getValue().sessions.size() >= evidence.leastSessions()) {
        List<Turn> turns =
            evidence.turns().stream().filter(turn -> turn.steps.stream().anyMatch(step -> step.hosts.contains(parts[1]) && !step.denied)).toList();
        if (turns.size() >= Evidence.REPEATED) {
          everywhere.put("WebFetch(domain:" + parts[1] + ")", turns);
        }
      }
    }
    allow(evidence, found, null, everywhere);
    Evidence.byProject(evidence.turns()).forEach((project, turns) -> allow(evidence, found, project, Evidence.under(turns, turn -> harmless(turn, false))));
  }

  private static List<String> harmless(Turn turn, boolean reads) {
    List<String> rules = new ArrayList<>();
    for (Turn.Step step : turn.steps) {
      if (step.command == null || step.denied || !ShellCommand.dangers(step.command).isEmpty()) {
        continue;
      }
      for (ShellCommand command : step.commands) {
        if (reads ? command.reads() : command.check() != null && !command.reads()) {
          rules.add("Bash(" + command.key() + ":*)");
        }
      }
    }
    return rules;
  }

  private static void allow(Evidence evidence, List<Candidate> found, Path project, Map<String, List<Turn>> rules) {
    Set<Turn> from = new LinkedHashSet<>();
    List<String> wanted = new ArrayList<>();
    StringBuilder counts = new StringBuilder();
    for (Map.Entry<String, List<Turn>> entry : Evidence.mostFirst(rules)) {
      String rule = entry.getKey();
      boolean often = evidence.repeated(entry.getValue(), rule.startsWith("WebFetch") ? Evidence.REPEATED : OFTEN);
      boolean decided = List.of("allow", "ask", "deny").stream().anyMatch(list -> evidence.setup().covering(list, rule, project).isPresent());
      if (often && !decided && wanted.size() < MOST_RULES) {
        wanted.add(rule);
        from.addAll(entry.getValue());
        counts.append(counts.length() == 0 ? "" : ", ").append(rule).append(" in ").append(entry.getValue().size()).append(" turns");
      }
    }
    if (wanted.isEmpty()) {
      return;
    }
    Candidate candidate =
        new Candidate(Candidate.PERMISSIONS, "allow", "Allow " + wanted.size() + " rules used all the time" + (project == null ? "" : " in " + project.getFileName())).from(from);
    candidate.tokens = 0;
    candidate.costUsd = 0;
    candidate.project = project == null ? null : project.toString();
    candidate.why = "Run often and never objected to: " + counts + ".";
    candidate.basis = "each saves a question, where the permission mode asks one; no tokens";
    for (Turn turn : from) {
      turn.steps.stream()
          .filter(step -> step.command != null && step.commands.stream().anyMatch(command -> wanted.contains("Bash(" + command.key() + ":*)")))
          .findFirst()
          .ifPresent(step -> candidate.seen(turn, step.command));
    }
    if (project != null) {
      candidate.note("A test or a build runs the project's code, with whatever it does.");
    }
    if (evidence.setup().known()) {
      candidate.note("Checked against the settings in effect: none of these is allowed, asked about or denied yet.");
    }
    candidate.draft(settings(evidence, project), "json", snippet("allow", wanted));
    found.add(candidate);
  }

  private static void restricted(Evidence evidence, List<Candidate> found) {
    List<String> deny = new ArrayList<>();
    List<String> ask = new ArrayList<>();
    Set<Turn> from = new LinkedHashSet<>();
    List<String> names = new ArrayList<>();
    for (ShellCommand.Danger danger : ShellCommand.DANGERS) {
      List<Turn> turns =
          evidence.turns().stream()
              .filter(turn -> turn.steps.stream().anyMatch(step -> step.command != null && ShellCommand.dangers(step.command).contains(danger)))
              .toList();
      List<String> rules =
          danger.rules().stream()
              .filter(rule -> evidence.setup().covering("deny", rule, null).isEmpty() && evidence.setup().covering("ask", rule, null).isEmpty())
              .toList();
      if (!turns.isEmpty() && !rules.isEmpty()) {
        (danger.deny() ? deny : ask).addAll(rules);
        names.add(danger.name() + " (" + turns.size() + ")");
        from.addAll(turns);
      }
    }
    Evidence.under(
            evidence.turns(),
            turn -> turn.steps.stream().filter(step -> step.denied && step.tool.equals("WebFetch")).flatMap(step -> step.hosts.stream()).toList())
        .forEach(
            (host, turns) -> {
              String rule = "WebFetch(domain:" + host + ")";
              if (evidence.setup().covering("deny", rule, null).isEmpty() && evidence.setup().covering("ask", rule, null).isEmpty()) {
                ask.add(rule);
                names.add("refused access to " + host + " (" + turns.size() + ")");
                from.addAll(turns);
              }
            });
    if (from.isEmpty()) {
      return;
    }
    Candidate candidate = new Candidate(Candidate.PERMISSIONS, "restrict", "Ask about or refuse what cannot be undone").from(from);
    candidate.tokens = 0;
    candidate.costUsd = 0;
    candidate.why = "Seen in the recordings: " + String.join(", ", names) + ". No rule of the settings covers these.";
    candidate.basis = "guards against loss; saves no tokens";
    for (Turn turn : from) {
      turn.steps.stream()
          .filter(step -> step.command != null && !ShellCommand.dangers(step.command).isEmpty())
          .findFirst()
          .ifPresent(step -> candidate.seen(turn, step.command));
    }
    candidate.note("A rule compares how a command begins: the same with its options in another order passes. A PreToolUse hook sees the whole line.");
    ObjectNode root = JSON.createObjectNode();
    ObjectNode permissions = root.putObject("permissions");
    if (!ask.isEmpty()) {
      ask.stream().distinct().forEach(permissions.putArray("ask")::add);
    }
    if (!deny.isEmpty()) {
      deny.forEach(permissions.putArray("deny")::add);
    }
    candidate.draft(settings(evidence, null), "json", HookCandidates.pretty(root));
    found.add(candidate);
  }

  private static void services(Evidence evidence, List<Candidate> found) {
    SERVICES.forEach(
        (program, service) -> {
          List<Turn> from = new ArrayList<>();
          long calls = 0;
          long failures = 0;
          for (Turn turn : evidence.turns()) {
            long here = 0;
            for (Turn.Step step : turn.steps) {
              if (step.commands.stream().anyMatch(command -> command.key().split(" ")[0].equals(program))) {
                here++;
                failures += step.failed ? 1 : 0;
              }
            }
            calls += here;
            if (here > 0) {
              from.add(turn);
            }
          }
          boolean connected =
              evidence.setup().mcpServers().stream()
                  .anyMatch(server -> (server.name() + " " + server.runs()).toLowerCase(java.util.Locale.ROOT).contains(service.toLowerCase(java.util.Locale.ROOT)));
          if (calls < MANY_CALLS || failures < MANY_FAILURES || !evidence.repeated(from) || connected) {
            return;
          }
          Candidate candidate = new Candidate(Candidate.PERMISSIONS, "mcp-server", "MCP server or wrapper for " + service + " instead of " + program).from(from);
          candidate.subject = program;
          candidate.occurrences = failures;
          candidate.tokens = 0;
          candidate.costUsd = 0;
          candidate.project = null;
          candidate.why =
              program + " was run " + calls + " times and failed " + failures
                  + " times. A server with typed calls, or a script that does the sign-in and returns only what is needed, fails less and prints less.";
          candidate.basis = "not estimated: it depends on why the calls failed";
          for (Turn turn : from) {
            turn.steps.stream()
                .filter(step -> step.failed && step.commands.stream().anyMatch(command -> command.key().split(" ")[0].equals(program)))
                .findFirst()
                .ifPresent(step -> candidate.seen(turn, step.command));
          }
          candidate.note("Look at the failures first: a wrong option is better told in CLAUDE.md than solved by a server, whose tools take context in every session.");
          if (program.equals("gh")) {
            candidate.draft("shell", "shell", "claude mcp add --transport http github https://api.githubcopilot.com/mcp/\n");
          }
          found.add(candidate);
        });
  }

  private static void unusedServers(Evidence evidence, List<Candidate> found) {
    Set<Path> projects = new LinkedHashSet<>(evidence.turns().stream().map(turn -> turn.project).filter(java.util.Objects::nonNull).toList());
    List<McpServer> unused =
        evidence.setup().mcpServers().stream()
            .filter(server -> server.project() == null || projects.contains(server.project()))
            .filter(server -> !evidence.totals().mcpServers.containsKey(server.calledAs()))
            .toList();
    if (unused.isEmpty()) {
      return;
    }
    Candidate candidate = new Candidate(Candidate.PERMISSIONS, "unused-mcp-servers", unused.size() + " MCP servers were not called in the period");
    candidate.action = Action.CLEAN_UP;
    candidate.occurrences = unused.size();
    candidate.existing = String.join("\n", unused.stream().map(server -> server.name() + " (" + server.scope() + ", " + server.source() + ")").toList());
    candidate.why = "A connected server is started for every session, and its tools take room in the context even when none is called.";
    candidate.basis = "not estimated: what a server's tools take is not recorded";
    StringBuilder commands = new StringBuilder();
    for (McpServer server : unused) {
      if (server.scope().equals("plugin")) {
        commands.append("# ").append(server.name()).append(": comes with a plugin; turn it off in /mcp or /plugin\n");
      } else {
        commands.append("claude mcp remove '").append(server.name().replace("'", "")).append("' -s ").append(server.scope());
        commands.append(server.project() == null ? "" : "  # in " + server.project()).append('\n');
      }
    }
    candidate.draft("shell", "shell", commands.toString());
    found.add(candidate);
  }

  private static String settings(Evidence evidence, Path project) {
    return evidence.folder(project).resolve("settings.json").toString();
  }

  private static String snippet(String list, List<String> rules) {
    ObjectNode root = JSON.createObjectNode();
    ArrayNode array = root.putObject("permissions").putArray(list);
    rules.forEach(array::add);
    return HookCandidates.pretty(root);
  }
}
