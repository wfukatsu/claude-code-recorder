package dev.ccrec.optimize;

import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ArrayNode;
import com.fasterxml.jackson.databind.node.ObjectNode;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Collection;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Set;

/** One change to the setup that the recordings speak for, with what speaks for it and a draft. */
final class Candidate {

  static final String SKILLS = "skills";
  static final String INSTRUCTIONS = "instructions";
  static final String HOOKS = "hooks";
  static final String AGENTS = "agents";
  static final String PERMISSIONS = "permissions";
  static final List<String> CATEGORIES = List.of(SKILLS, INSTRUCTIONS, HOOKS, AGENTS, PERMISSIONS);

  /** New to the setup, a change to something in it, or something to take out of it. */
  enum Action {
    NEW("new"),
    IMPROVE("improve"),
    CLEAN_UP("clean-up");

    final String name;

    Action(String name) {
      this.name = name;
    }
  }

  private static final ObjectMapper JSON = new ObjectMapper();
  private static final int MOST_EVIDENCE = 4;

  final String category;
  final String kind;
  Action action = Action.NEW;
  final String title;
  String why = "";
  /** What it is about, when the file of its draft does not tell it from others. */
  String subject;
  /** The top of the project it is for; null for all of the person's. */
  String project;
  long occurrences;
  final Set<String> sessions = new LinkedHashSet<>();
  /** What the turns it comes from took, not what it would save. */
  long tokens;
  double costUsd;
  long savedTurns;
  long savedTokens;
  double savedUsd;
  String basis = "";
  /** The thing of the setup it changes or takes out. */
  String existing;
  String draftPath;
  String draftLanguage;
  String draft;
  private final List<ObjectNode> evidence = new ArrayList<>();
  private final List<String> notes = new ArrayList<>();

  Candidate(String category, String kind, String title) {
    this.category = category;
    this.kind = kind;
    this.title = title;
  }

  /** Counts turns as what it comes from, each once. */
  Candidate from(Collection<Turn> turns) {
    occurrences = turns.size();
    for (Turn turn : turns) {
      sessions.add(turn.session.sessionId());
      tokens += turn.tokens;
      costUsd += turn.costUsd;
    }
    return this;
  }

  Candidate seen(Turn turn, String text) {
    if (evidence.size() < MOST_EVIDENCE) {
      evidence.add(
          JSON.createObjectNode()
              .put("sessionId", turn.session.sessionId())
              .put("at", Instant.ofEpochMilli(turn.at).toString())
              .put("project", turn.project == null ? "" : turn.project.toString())
              .put("quote", Masking.quote(text, 240)));
    }
    return this;
  }

  Candidate note(String note) {
    notes.add(note);
    return this;
  }

  Candidate draft(String path, String language, String content) {
    draftPath = path;
    draftLanguage = language;
    draft = content;
    return this;
  }

  /**
   * What it is ranked by: how often × in how many sessions × the tokens involved, in thousands. One
   * is added to the tokens, so that what costs none, such as a permission, is still ranked.
   */
  double score() {
    return occurrences * Math.max(1, sessions.size()) * (1 + Math.max(savedTokens, tokens) / 1000.0);
  }

  /** The same for the same thing in another run: without the counts, which change. */
  String key() {
    String about = subject != null ? subject : draftPath != null ? draftPath : "";
    return String.join("|", kind, project == null ? "" : project, Masking.quote(about, 200));
  }

  ObjectNode json(String id) {
    ObjectNode node = JSON.createObjectNode();
    node.put("id", id);
    node.put("key", key());
    node.put("category", category);
    node.put("kind", kind);
    node.put("action", action.name);
    node.put("title", Masking.quote(title, 160));
    node.put("why", Masking.mask(why));
    node.put("scope", project == null ? "user" : "project");
    node.put("project", project);
    ObjectNode roi = node.putObject("roi");
    roi.put("score", Math.round(score() * 10) / 10.0);
    roi.put("occurrences", occurrences);
    roi.put("sessions", sessions.size());
    roi.put("tokens", tokens);
    roi.put("costUsd", rounded(costUsd));
    ObjectNode savings = node.putObject("savings");
    savings.put("turns", savedTurns);
    savings.put("tokens", savedTokens);
    savings.put("costUsd", rounded(savedUsd));
    savings.put("basis", basis);
    node.put("existing", existing == null ? null : Masking.mask(existing));
    ArrayNode seen = node.putArray("evidence");
    evidence.forEach(seen::add);
    if (!notes.isEmpty()) {
      ArrayNode list = node.putArray("notes");
      notes.forEach(note -> list.add(Masking.mask(note)));
    }
    if (draft != null) {
      node.putObject("draft").put("path", draftPath).put("language", draftLanguage).put("content", Masking.mask(draft));
    }
    return node;
  }

  static double rounded(double usd) {
    return Math.round(usd * 10_000) / 10_000.0;
  }
}
