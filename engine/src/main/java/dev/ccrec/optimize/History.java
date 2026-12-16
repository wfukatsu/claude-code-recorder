package dev.ccrec.optimize;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ArrayNode;
import com.fasterxml.jackson.databind.node.ObjectNode;
import java.io.IOException;
import java.nio.file.DirectoryStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * The runs the skill and the app keep under {@code setup-optimizer/runs} of ccrec's folder: what was
 * proposed, so that the next run can say what became of it. They write them; this only reads.
 */
final class History {

  private static final ObjectMapper JSON = new ObjectMapper();

  private History() {}

  /** The latest run over the same target and category, or null. */
  static JsonNode last(Path home, SetupOptimizer.Request request, String target, String category) {
    Path runs = home == null ? null : home.resolve("setup-optimizer").resolve("runs");
    if (runs == null || !Files.isDirectory(runs)) {
      return null;
    }
    JsonNode latest = null;
    try (DirectoryStream<Path> files = Files.newDirectoryStream(runs, "*.json")) {
      for (Path file : files) {
        JsonNode run;
        try {
          run = JSON.readTree(Files.readString(file));
        } catch (IOException e) {
          continue; // one that is broken does not keep the others from being read
        }
        JsonNode of = run.path("target");
        boolean same =
            of.path("kind").asText().equals(target)
                && run.path("category").asText("all").equals(category)
                && (!target.equals("project") || of.path("project").asText().equals(request.project()))
                && (!target.equals("session") || of.path("sessionId").asText().equals(request.sessionId()));
        if (same && (latest == null || run.path("until").asText().compareTo(latest.path("until").asText()) > 0)) {
          latest = run;
        }
      }
    } catch (IOException e) {
      return null;
    }
    return latest;
  }

  /**
   * What became of what the last run proposed. One that is {@code gone} was taken up, or the work it
   * came from did not come up again: the setup tells which.
   */
  static ObjectNode compare(JsonNode last, List<Candidate> now, int sessions) {
    ObjectNode node = JSON.createObjectNode();
    node.put("until", last.path("until").asText());
    node.put("report", last.path("report").asText(null));
    node.put("sessions", last.path("sessions").asInt());
    Map<String, Candidate> found = new HashMap<>();
    now.forEach(candidate -> found.put(candidate.key(), candidate));
    ArrayNode proposals = node.putArray("proposals");
    for (JsonNode proposal : last.path("proposals")) {
      ObjectNode one = proposals.addObject();
      one.put("key", proposal.path("key").asText());
      one.put("title", Masking.quote(proposal.path("title").asText(), 160));
      Candidate candidate = found.get(proposal.path("key").asText());
      one.put("status", candidate == null ? "gone" : "still-there");
      one.put("perSessionThen", perSession(proposal.path("occurrences").asLong(), last.path("sessions").asInt()));
      one.put("perSessionNow", perSession(candidate == null ? 0 : candidate.occurrences, sessions));
    }
    Set<String> known = new HashSet<>();
    last.path("candidates").forEach(key -> known.add(key.asText()));
    ArrayNode fresh = node.putArray("newSince");
    now.stream().map(Candidate::key).filter(key -> !known.contains(key)).forEach(fresh::add);
    return node;
  }

  private static double perSession(long occurrences, int sessions) {
    return sessions == 0 ? 0 : Math.round(1000.0 * occurrences / sessions) / 1000.0;
  }
}
