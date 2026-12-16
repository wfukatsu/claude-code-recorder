package dev.ccrec.ui;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import dev.ccrec.extensions.ExtensionReport;
import dev.ccrec.ingest.Ingester;
import dev.ccrec.model.Account;
import dev.ccrec.redact.Redactor;
import dev.ccrec.store.RecordStore;
import dev.ccrec.store.ScalarDbRecordStore;
import dev.ccrec.sync.Syncer;
import java.io.IOException;
import java.net.Socket;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.Properties;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** The UI's server over a real store on SQLite, spoken to over HTTP as a browser would. */
class UiServerTest {

  private static final String TOKEN = "0123456789abcdef0123456789abcdef";
  private static final String SESSION = "11111111-2222-3333-4444-555555555555";
  private static final ObjectMapper JSON = new ObjectMapper();
  private final HttpClient client = HttpClient.newBuilder().followRedirects(HttpClient.Redirect.NEVER).build();

  private static RecordStore store(Path dir) throws IOException {
    Properties properties = new Properties();
    properties.setProperty("scalar.db.storage", "jdbc");
    properties.setProperty(
        "scalar.db.contact_points", "jdbc:sqlite:" + dir.resolve("test.sqlite3") + "?busy_timeout=10000");
    properties.setProperty("scalar.db.username", "");
    properties.setProperty("scalar.db.password", "");
    properties.setProperty("scalar.db.transaction_manager", "consensus-commit");
    RecordStore store = new ScalarDbRecordStore(properties);

    String longOutput = "line of output\\n".repeat(200);
    Path transcript = dir.resolve(SESSION + ".jsonl");
    Files.writeString(
        transcript,
        String.join(
                "\n",
                "{\"type\":\"user\",\"timestamp\":\"2026-10-07T01:00:01.000Z\",\"cwd\":\"/work/app\",\"promptSource\":\"typed\","
                    + "\"message\":{\"role\":\"user\",\"content\":\"<script>alert(1)</script> list the files\"}}",
                "{\"type\":\"assistant\",\"timestamp\":\"2026-10-07T01:00:05.000Z\",\"message\":{\"id\":\"m1\","
                    + "\"model\":\"claude-opus-5-5\",\"stop_reason\":\"tool_use\",\"usage\":{\"input_tokens\":10,"
                    + "\"output_tokens\":20},\"content\":[{\"type\":\"tool_use\",\"id\":\"t1\",\"name\":\"Bash\","
                    + "\"input\":{\"command\":\"ls\"}}]}}",
                "{\"type\":\"user\",\"timestamp\":\"2026-10-07T01:00:06.000Z\",\"message\":{\"role\":\"user\",\"content\":["
                    + "{\"type\":\"tool_result\",\"tool_use_id\":\"t1\",\"content\":\"" + longOutput + "\"}]}}",
                "{\"type\":\"attachment\",\"timestamp\":\"2026-10-07T01:00:07.000Z\",\"attachment\":{\"type\":\"hook_success\"}}",
                "{\"type\":\"ai-title\",\"aiTitle\":\"Listing files\"}")
            + "\n");
    Ingester ingester = new Ingester(store, Redactor.standard(), Syncer.NONE, true, "host-1");
    ingester.ingestSession(transcript, SESSION, new Account("acct-alice", "alice@example.com", "Alice", "org-1", null, "oauth"));
    Path other = dir.resolve("99999999-2222-3333-4444-555555555555.jsonl");
    Files.writeString(
        other,
        "{\"type\":\"user\",\"timestamp\":\"2026-10-06T01:00:01.000Z\",\"message\":{\"role\":\"user\",\"content\":\"hello\"}}\n");
    ingester.ingestSession(
        other, "99999999-2222-3333-4444-555555555555", new Account("acct-bob", null, "Bob", "org-1", null, "env"));
    return store;
  }

  private HttpResponse<String> get(UiServer server, String path, boolean withCookie) throws Exception {
    HttpRequest.Builder request = HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + path));
    if (withCookie) {
      request.header("Cookie", "other=1; ccrec_ui_" + server.port() + "=" + TOKEN);
    }
    return client.send(request.build(), HttpResponse.BodyHandlers.ofString(StandardCharsets.UTF_8));
  }

  private JsonNode json(UiServer server, String path) throws Exception {
    HttpResponse<String> response = get(server, path, true);
    assertEquals(200, response.statusCode(), path + ": " + response.body());
    assertTrue(response.headers().firstValue("Content-Type").orElse("").startsWith("application/json"));
    return JSON.readTree(response.body());
  }

  @Test
  void nothingIsServedWithoutTheTokenOfTheRunOrUnderAnotherName(@TempDir Path dir) throws Exception {
    try (RecordStore store = store(dir);
        UiServer server = new UiServer(store, "acct-alice", 0, TOKEN)) {
      server.start();
      assertEquals(401, get(server, "/", false).statusCode());
      assertEquals(401, get(server, "/api/accounts", false).statusCode());
      assertEquals(401, get(server, "/app.js", false).statusCode());
      assertEquals(401, get(server, "/?token=" + "f".repeat(32), false).statusCode());

      // The address the launcher opens trades the token for a cookie and drops it from the URL.
      HttpResponse<String> first = get(server, "/?token=" + TOKEN, false);
      assertEquals(302, first.statusCode());
      assertEquals("/", first.headers().firstValue("Location").orElseThrow());
      String cookie = first.headers().firstValue("Set-Cookie").orElseThrow();
      assertTrue(cookie.startsWith("ccrec_ui_" + server.port() + "=" + TOKEN + ";"), cookie);
      assertTrue(cookie.contains("HttpOnly") && cookie.contains("SameSite=Strict"), cookie);

      HttpResponse<String> page = get(server, "/", true);
      assertEquals(200, page.statusCode());
      assertTrue(page.body().contains("/app.js"));
      assertTrue(page.headers().firstValue("Content-Security-Policy").orElse("").contains("default-src 'self'"));
      assertEquals("nosniff", page.headers().firstValue("X-Content-Type-Options").orElseThrow());
      assertEquals(200, get(server, "/app.css", true).statusCode());
      assertEquals(200, get(server, "/render.js", true).statusCode());
      HttpResponse<String> icon = get(server, "/icon.svg", true);
      assertEquals(200, icon.statusCode());
      assertEquals("image/svg+xml", icon.headers().firstValue("Content-Type").orElseThrow());
      assertTrue(icon.body().startsWith("<svg"));
      for (String image : List.of("/icon-32.png", "/icon-180.png", "/favicon.ico")) {
        assertEquals(200, get(server, image, true).statusCode(), image);
        assertEquals(401, get(server, image, false).statusCode(), image + " is behind the token like everything else");
      }
      assertEquals("image/png", get(server, "/icon-32.png", true).headers().firstValue("Content-Type").orElseThrow());
      assertEquals(404, get(server, "/app.js.map", true).statusCode());
      assertEquals(404, get(server, "/api/nothing", true).statusCode());

      // A page elsewhere that points a name of its own at 127.0.0.1 arrives with that name as Host.
      assertTrue(raw(server, "GET /api/accounts HTTP/1.1", "evil.example:" + server.port()).startsWith("HTTP/1.1 403"));
      assertTrue(raw(server, "GET /api/accounts HTTP/1.1", "localhost:" + server.port()).startsWith("HTTP/1.1 200"));
      assertTrue(raw(server, "GET /../../etc/passwd HTTP/1.1", "127.0.0.1:" + server.port()).startsWith("HTTP/1.1 404"));
      assertTrue(raw(server, "POST /api/accounts HTTP/1.1", "127.0.0.1:" + server.port()).startsWith("HTTP/1.1 405"));
    }
  }

  /** A request the way no HTTP client library lets it be written: any Host, any path. */
  private static String raw(UiServer server, String requestLine, String host) throws IOException {
    try (Socket socket = new Socket("127.0.0.1", server.port())) {
      socket
          .getOutputStream()
          .write(
              (requestLine + "\r\nHost: " + host + "\r\nCookie: ccrec_ui_" + server.port() + "=" + TOKEN
                      + "\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
                  .getBytes(StandardCharsets.US_ASCII));
      return new String(socket.getInputStream().readAllBytes(), StandardCharsets.UTF_8);
    }
  }

  @Test
  void theApiServesAccountsSessionsRecordsAndContent(@TempDir Path dir) throws Exception {
    try (RecordStore store = store(dir);
        UiServer server = new UiServer(store, "acct-alice", 0, TOKEN)) {
      server.start();

      JsonNode accounts = json(server, "/api/accounts");
      assertEquals("acct-alice", accounts.path("current").asText());
      assertEquals(2, accounts.path("accounts").size(), "every account in the store, not the caller's alone");
      assertEquals("alice@example.com", accounts.path("accounts").get(0).path("email").asText());

      JsonNode sessions = json(server, "/api/sessions");
      assertEquals(1, sessions.size(), "the caller's own by default");
      assertEquals(SESSION, sessions.get(0).path("sessionId").asText());
      assertEquals("Listing files", sessions.get(0).path("title").asText());
      assertEquals(1, sessions.get(0).path("usage").path("messages").asInt());
      assertEquals(20, sessions.get(0).path("usage").path("outputTokens").asInt());
      assertEquals("claude-opus-5-5", sessions.get(0).path("models").get(0).asText());
      assertEquals(20, sessions.get(0).path("usageByModel").get(0).path("outputTokens").asInt());
      assertEquals(1, json(server, "/api/sessions?account=acct-bob").size());
      assertEquals(0, json(server, "/api/sessions?account=nobody").size());

      JsonNode summary = json(server, "/api/sessions/" + SESSION);
      assertEquals(1, summary.path("prompts").asInt());
      assertEquals("Bash", summary.path("tools").get(0).path("tool").asText());
      assertEquals(1, summary.path("kinds").path("tool_result").asInt());
      assertEquals("main", summary.path("agents").get(0).asText());
      assertEquals(404, get(server, "/api/sessions/never-recorded", true).statusCode());

      JsonNode all = json(server, "/api/sessions/" + SESSION + "/records");
      assertEquals(4, all.path("total").asInt());
      assertEquals("user_prompt", all.path("records").get(0).path("kind").asText());
      assertTrue(all.path("records").get(0).path("whole").asBoolean());
      assertEquals(
          "<script>alert(1)</script> list the files",
          all.path("records").get(0).path("text").asText(),
          "text goes out as it was recorded; the page puts it in as text");
      assertEquals("typed", all.path("records").get(0).path("attributes").path("prompt_source").asText());

      JsonNode newestFirst = json(server, "/api/sessions/" + SESSION + "/records?order=desc&limit=2");
      assertEquals(4, newestFirst.path("total").asInt());
      assertEquals(
          List.of("context", "tool_result"),
          List.of(newestFirst.path("records").get(0).path("kind").asText(), newestFirst.path("records").get(1).path("kind").asText()),
          "from the last record back");
      assertEquals(
          "user_prompt",
          json(server, "/api/sessions/" + SESSION + "/records?order=desc&offset=3").path("records").get(0).path("kind").asText());
      assertEquals(0, json(server, "/api/sessions/" + SESSION + "/records?offset=99").path("records").size());

      JsonNode tools = json(server, "/api/sessions/" + SESSION + "/records?kinds=tool_use,tool_result&offset=1&limit=5");
      assertEquals(2, tools.path("total").asInt(), "of the kinds asked for");
      assertEquals(1, tools.path("records").size(), "from the offset on");
      JsonNode result = tools.path("records").get(0);
      assertEquals("tool_result", result.path("kind").asText());
      assertEquals("t1", result.path("toolUseId").asText());
      assertEquals(300, result.path("text").asText().length(), "only the beginning of a long text");
      assertFalse(result.path("whole").asBoolean());

      String content = json(server, "/api/content/" + result.path("contentHash").asText()).path("text").asText();
      assertEquals(3000, content.length());
      assertEquals(404, get(server, "/api/content/" + "0".repeat(64), true).statusCode());
      assertEquals(404, get(server, "/api/content/not-a-hash", true).statusCode());
    }
  }

  @Test
  void theStatusSaysWhatTheHooksHoldAndWhereItRecordsWithoutTheWayIn(@TempDir Path dir) throws Exception {
    Path home = Files.createDirectories(dir.resolve("home"));
    Path spool = Files.createDirectories(home.resolve("spool"));
    Files.createDirectories(home.resolve("logs"));
    Files.writeString(home.resolve("config.json"), "{\"recordThinking\":true,\"redact\":true,\"exclude\":[\"context/hook_success\"]}");
    Files.writeString(home.resolve("logs").resolve("ingest.log"), "2026-10-08T05:10:30.561Z Stop s1\ns1  files=1  new lines=23  new records=15\n");
    Path config = home.resolve("database.properties");
    Files.writeString(
        config,
        "scalar.db.storage=jdbc\nscalar.db.contact_points=jdbc:postgresql://app:hunter2@db.example.com/ccrec?password=hunter2&ssl=true\n"
            + "scalar.db.password=hunter2\n");
    // One session recorded since it was last asked for, one still waiting, one entry that cannot be read.
    Files.writeString(
        spool.resolve("s1.json"),
        "{\"session_id\":\"s1\",\"last_event\":\"SubagentStop\",\"updated_at\":\"2026-10-08T05:10:31.000Z\","
            + "\"ingest_requested_at\":\"2026-10-08T05:10:30.000Z\",\"ended\":false}");
    Files.writeString(spool.resolve("s1.done"), "2026-10-08T05:10:30.500Z");
    Files.writeString(
        spool.resolve("s2.json"),
        "{\"session_id\":\"s2\",\"last_event\":\"Stop\",\"updated_at\":\"2026-10-08T06:00:00.000Z\","
            + "\"ingest_requested_at\":\"2026-10-08T06:00:00.000Z\",\"ended\":false}");
    Files.writeString(spool.resolve("s3.json"), "{broken");
    Files.writeString(spool.resolve("s4.json.bad"), "{broken");

    JsonNode launcher = JSON.readTree("{\"version\":\"0.1.0\",\"hooksInstalled\":true}");
    try (RecordStore store = store(dir);
        UiServer server = new UiServer(store, "acct-alice", 0, TOKEN, home, config, launcher)) {
      server.start();
      HttpResponse<String> response = get(server, "/api/status", true);
      assertEquals(200, response.statusCode());
      assertFalse(response.body().contains("hunter2"), "the password is nowhere in it");
      JsonNode status = JSON.readTree(response.body());

      assertTrue(status.path("launcher").path("hooksInstalled").asBoolean());
      assertEquals(2, status.path("accounts").asInt());
      assertEquals("jdbc", status.path("database").path("storage").asText());
      assertTrue(status.path("database").path("contactPoints").asText().contains("db.example.com/ccrec"));
      assertEquals("context/hook_success", status.path("settings").path("exclude").get(0).asText());
      assertEquals(2, status.path("ingestLog").size());

      JsonNode queue = status.path("queue");
      assertEquals(1, queue.path("waiting").asInt());
      assertEquals("2026-10-08T06:00:00.000Z", queue.path("oldestWaiting").asText());
      assertEquals(2, queue.path("unreadable").asInt());
      assertEquals("s2", queue.path("entries").get(0).path("sessionId").asText(), "the latest first");
      assertTrue(queue.path("entries").get(0).path("waiting").asBoolean());
      assertEquals("SubagentStop", queue.path("entries").get(1).path("lastEvent").asText());
      assertFalse(queue.path("entries").get(1).path("waiting").asBoolean());
    }
  }

  private HttpResponse<String> post(UiServer server, String body, String... headers) throws Exception {
    HttpRequest.Builder request =
        HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + "/api/sessions/delete"))
            .header("Cookie", "ccrec_ui_" + server.port() + "=" + TOKEN)
            .POST(HttpRequest.BodyPublishers.ofString(body));
    for (int i = 0; i < headers.length; i += 2) {
      request.header(headers[i], headers[i + 1]);
    }
    return client.send(request.build(), HttpResponse.BodyHandlers.ofString(StandardCharsets.UTF_8));
  }

  @Test
  void aSessionIsDeletedOnlyByARequestThePageItselfCanMake(@TempDir Path dir) throws Exception {
    Path home = Files.createDirectories(dir.resolve("home"));
    Path spool = Files.createDirectories(home.resolve("spool"));
    Files.writeString(spool.resolve(SESSION + ".json"), "{\"session_id\":\"" + SESSION + "\"}");
    String body = "{\"sessionIds\":[\"" + SESSION + "\",\"never-recorded\"]}";
    try (RecordStore store = store(dir);
        UiServer server = new UiServer(store, "acct-alice", 0, TOKEN, home, null, JSON.createObjectNode())) {
      server.start();
      String json = "application/json";

      // What a form on another site can send, token cookie and all, is refused.
      assertEquals(403, post(server, body, "Content-Type", "text/plain").statusCode());
      assertEquals(403, post(server, body, "Content-Type", json).statusCode(), "without the header of ours");
      assertEquals(
          403, post(server, body, "Content-Type", json, "X-Ccrec-Ui", "1", "Origin", "https://evil.example").statusCode());
      assertEquals(400, post(server, "{\"sessionIds\":[]}", "Content-Type", json, "X-Ccrec-Ui", "1").statusCode());
      assertEquals(400, post(server, "not json", "Content-Type", json, "X-Ccrec-Ui", "1").statusCode());
      assertEquals(200, get(server, "/api/sessions/" + SESSION, true).statusCode(), "nothing was deleted so far");
      assertEquals(401, get(server, "/api/sessions/delete", false).statusCode());

      HttpResponse<String> done =
          post(server, body, "Content-Type", json, "X-Ccrec-Ui", "1", "Origin", "http://127.0.0.1:" + server.port());
      assertEquals(200, done.statusCode(), done.body());
      JsonNode deleted = JSON.readTree(done.body()).path("deleted");
      assertTrue(deleted.get(0).path("found").asBoolean());
      assertEquals(4, deleted.get(0).path("records").asInt());
      assertFalse(deleted.get(1).path("found").asBoolean());

      assertEquals(404, get(server, "/api/sessions/" + SESSION, true).statusCode());
      assertEquals(0, json(server, "/api/sessions").size());
      assertEquals(1, json(server, "/api/sessions?account=acct-bob").size(), "another account's session is untouched");
      assertFalse(Files.exists(spool.resolve(SESSION + ".json")));
      assertTrue(Files.exists(spool.resolve(SESSION + ".ignored")), "the hooks are told to leave it alone");
      assertFalse(Files.exists(spool.resolve("never-recorded.ignored")));
    }
  }

  private static String call(String id, String tool, String input) {
    return "{\"type\":\"assistant\",\"timestamp\":\"2026-10-07T02:00:00.000Z\",\"message\":{\"id\":\"m" + id
        + "\",\"model\":\"claude-opus-5-5\",\"content\":[{\"type\":\"tool_use\",\"id\":\"" + id + "\",\"name\":\"" + tool
        + "\",\"input\":" + input + "}]}}";
  }

  private static String back(String id, String text, boolean failed) {
    return "{\"type\":\"user\",\"timestamp\":\"2026-10-07T02:00:01.000Z\",\"message\":{\"role\":\"user\",\"content\":["
        + "{\"type\":\"tool_result\",\"tool_use_id\":\"" + id + "\",\"is_error\":" + failed + ",\"content\":\"" + text + "\"}]}}";
  }

  @Test
  void whatReachedBeyondThisMachineIsGatheredByDestination(@TempDir Path dir) throws Exception {
    Path home = Files.createDirectories(dir.resolve("home"));
    Files.writeString(home.resolve("config.json"), "{\"localMcpServers\":[\"serena\"]}");
    String session = "77777777-2222-3333-4444-555555555555";
    // A command far longer than what a record keeps at hand, with the address at its very end.
    String longCommand = "echo " + "x".repeat(1500) + " && curl -s https://api.example.com/v1/items";
    try (RecordStore store = store(dir)) {
      Path transcript = dir.resolve(session + ".jsonl");
      Files.writeString(
          transcript,
          String.join(
                  "\n",
                  call("n1", "WebFetch", "{\"url\":\"https://docs.example.com/guide\",\"prompt\":\"read\"}"),
                  back("n1", "the guide", false),
                  call("n2", "Bash", "{\"command\":\"" + longCommand + "\"}"),
                  back("n2", "curl: (22) 500", true),
                  call("n3", "Bash", "{\"command\":\"curl -s http://127.0.0.1:4127/api/status && git status\"}"),
                  back("n3", "ok", false),
                  call("n4", "mcp__team_wiki__search", "{\"query\":\"design\"}"),
                  back("n4", "2 pages", false),
                  call("n5", "mcp__serena__find_symbol", "{\"name\":\"x\"}"),
                  back("n5", "found", false),
                  call("n6", "Bash", "{\"command\":\"curl -s https://api.example.com/v1/other\"}"),
                  back("n6", "{}", false))
              + "\n");
      new Ingester(store, Redactor.standard(), Syncer.NONE, true, "host-1")
          .ingestSession(transcript, session, new Account("acct-alice", null, null, "org-1", null, "env"));

      try (UiServer server = new UiServer(store, "acct-alice", 0, TOKEN, home, null, JSON.createObjectNode())) {
        server.start();
        JsonNode summary = json(server, "/api/sessions/" + session + "/network");
        assertEquals(4, summary.path("calls").asInt(), "the local curl and the local MCP server are not among them");
        assertEquals(2, summary.path("categories").path("shell").asInt());
        JsonNode first = summary.path("hosts").get(0);
        assertEquals("api.example.com", first.path("host").asText(), "the most called first");
        assertEquals(2, first.path("calls").asInt());
        assertEquals(1, first.path("errors").asInt());
        assertEquals("curl: (22) 500".length() + 2, first.path("receivedBytes").asInt());
        assertTrue(first.path("sentBytes").asInt() > 1500);

        JsonNode all = json(server, "/api/sessions/" + session + "/records?network=1");
        assertEquals(8, all.path("total").asInt(), "four calls and what came back for each");
        assertEquals("docs.example.com", all.path("records").get(0).path("network").path("hosts").get(0).asText());
        assertEquals("web", all.path("records").get(0).path("network").path("category").asText());

        JsonNode toOne = json(server, "/api/sessions/" + session + "/records?network=1&host=api.example.com&order=desc");
        assertEquals(4, toOne.path("total").asInt());
        assertEquals("tool_result", toOne.path("records").get(0).path("kind").asText());
        assertEquals(2, json(server, "/api/sessions/" + session + "/records?network=1&categories=mcp").path("total").asInt());

        // In the conversation, a call that reached out says so; one that stayed here does not.
        JsonNode calls = json(server, "/api/sessions/" + session + "/records?kinds=tool_use");
        assertEquals(6, calls.path("total").asInt());
        assertTrue(calls.path("records").get(1).has("network"));
        assertFalse(calls.path("records").get(2).has("network"));
        assertFalse(calls.path("records").get(4).has("network"));
      }
    }
  }

  @Test
  void recordsComeInTheOrderTheyHappenedASubAgentsAmongTheMainThreads(@TempDir Path dir) throws Exception {
    String session = "88888888-2222-3333-4444-555555555555";
    String said = "{\"type\":\"%s\",\"timestamp\":\"2026-10-07T%s.000Z\",\"message\":{\"role\":\"%s\",\"content\":%s}}";
    try (RecordStore store = store(dir)) {
      Path transcript = dir.resolve(session + ".jsonl");
      Files.writeString(
          transcript,
          String.join(
                  "\n",
                  String.format(said, "user", "01:00:00", "user", "\"morning\""),
                  // No time of its own: it stays where it stands in the transcript.
                  "{\"type\":\"system\",\"subtype\":\"informational\",\"content\":\"a note\"}",
                  String.format(said, "user", "09:00:00", "user", "\"evening\""))
              + "\n");
      Path subagents = Files.createDirectories(dir.resolve(session).resolve("subagents"));
      Files.writeString(subagents.resolve("agent-abc.jsonl"), String.format(said, "user", "01:05:00", "user", "\"look around\"") + "\n");
      new Ingester(store, Redactor.standard(), Syncer.NONE, true, "host-1")
          .ingestSession(transcript, session, new Account("acct-alice", null, null, "org-1", null, "env"));

      try (UiServer server = new UiServer(store, "acct-alice", 0, TOKEN)) {
        server.start();
        java.util.function.Function<JsonNode, List<String>> texts =
            page -> {
              List<String> out = new java.util.ArrayList<>();
              page.path("records").forEach(r -> out.add(r.path("text").asText()));
              return out;
            };
        assertEquals(
            List.of("morning", "a note", "look around", "evening"),
            texts.apply(json(server, "/api/sessions/" + session + "/records")));
        assertEquals(
            List.of("evening", "look around", "a note", "morning"),
            texts.apply(json(server, "/api/sessions/" + session + "/records?order=desc")),
            "the latest first, not the sub-agent's because it is stored last");
        assertEquals(List.of("look around"), texts.apply(json(server, "/api/sessions/" + session + "/records?agent=abc")));
      }
    }
  }
  @Test
  void aSessionIsHandedOverAsAMarkdownFileToSave(@TempDir Path dir) throws Exception {
    try (RecordStore store = store(dir);
        UiServer server = new UiServer(store, "acct-alice", 0, TOKEN)) {
      server.start();
      String path = "/api/sessions/" + SESSION + "/export.md";
      assertEquals(401, get(server, path, false).statusCode());

      HttpResponse<String> response = get(server, path + "?lang=ja", true);
      assertEquals(200, response.statusCode(), response.body());
      assertTrue(response.headers().firstValue("Content-Type").orElse("").startsWith("text/markdown"));
      String disposition = response.headers().firstValue("Content-Disposition").orElse("");
      assertTrue(disposition.startsWith("attachment; filename=\"2026-10-07_Listing-files_11111111.md\""), disposition);
      assertTrue(response.body().startsWith("# Listing files\n"), response.body());
      assertTrue(response.body().contains("## ユーザー · "), response.body());
      assertTrue(response.body().contains("<summary>Bash: <code>ls</code></summary>"), response.body());

      assertFalse(get(server, path + "?tools=0", true).body().contains("<summary>Bash"));
      assertEquals(404, get(server, "/api/sessions/nope/export.md", true).statusCode());
    }
  }

  @Test
  void bearerTokenAuthenticatesHealthIngestAndDeleteForNativeApp(@TempDir Path dir) throws Exception {
    Path home = Files.createDirectories(dir.resolve("home"));
    Files.createDirectories(home.resolve("spool"));
    java.util.concurrent.atomic.AtomicReference<String> lastRequested = new java.util.concurrent.atomic.AtomicReference<>();
    UiServer.IngestHandler handler =
        sessionId -> {
          lastRequested.set(sessionId);
          return new UiServer.IngestResult(1, 0, 0);
        };
    try (RecordStore store = store(dir);
        UiServer server =
            new UiServer(store, "acct-alice", 0, TOKEN, home, null, JSON.createObjectNode(), handler)) {
      server.start();

      // Wrong bearer token is rejected.
      HttpRequest bad =
          HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + "/api/health"))
              .header("Authorization", "Bearer " + "f".repeat(32))
              .build();
      assertEquals(401, client.send(bad, HttpResponse.BodyHandlers.ofString()).statusCode());

      // Valid bearer token accesses health without any cookie.
      HttpRequest healthReq =
          HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + "/api/health"))
              .header("Authorization", "Bearer " + TOKEN)
              .build();
      HttpResponse<String> healthResp = client.send(healthReq, HttpResponse.BodyHandlers.ofString());
      assertEquals(200, healthResp.statusCode());
      JsonNode health = JSON.readTree(healthResp.body());
      assertEquals("ok", health.path("status").asText());
      assertEquals(1, health.path("protocolVersion").asInt());
      assertTrue(health.path("pid").asLong() > 0);

      // POST /api/ingest triggers handler with sessionId.
      HttpRequest ingestReq =
          HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + "/api/ingest"))
              .header("Authorization", "Bearer " + TOKEN)
              .header("Content-Type", "application/json")
              .POST(HttpRequest.BodyPublishers.ofString("{\"sessionId\":\"sess-42\"}"))
              .build();
      HttpResponse<String> ingestResp = client.send(ingestReq, HttpResponse.BodyHandlers.ofString());
      assertEquals(200, ingestResp.statusCode(), ingestResp.body());
      assertEquals("sess-42", lastRequested.get());
      assertEquals(1, JSON.readTree(ingestResp.body()).path("ingested").asInt());

      // POST /api/sessions/delete works with Bearer auth and refreshes summary-cache.json.
      HttpRequest deleteReq =
          HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + "/api/sessions/delete"))
              .header("Authorization", "Bearer " + TOKEN)
              .header("Content-Type", "application/json")
              .POST(HttpRequest.BodyPublishers.ofString("{\"sessionIds\":[\"" + SESSION + "\"]}"))
              .build();
      HttpResponse<String> deleteResp = client.send(deleteReq, HttpResponse.BodyHandlers.ofString());
      assertEquals(200, deleteResp.statusCode(), deleteResp.body());
      assertTrue(Files.isRegularFile(dev.ccrec.cli.SummaryCache.file(home)));
    }
  }

  @Test
  void nativeAppEndpointsSupportConfigNetworkSummaryDeleteByAgeVacuumAndSse(@TempDir Path dir) throws Exception {
    Path home = Files.createDirectories(dir.resolve("home"));
    Files.createDirectories(home.resolve("spool"));
    Path dbConfig = home.resolve("database.properties");
    Path sqlite = dir.resolve("test.sqlite3");
    Files.writeString(
        dbConfig,
        "scalar.db.storage=jdbc\nscalar.db.contact_points=jdbc:sqlite:" + sqlite + "?busy_timeout=10000\n"
            + "scalar.db.username=\nscalar.db.password=\nscalar.db.transaction_manager=consensus-commit\n");

    UiServer.ImportHandler importHandler = paths -> new UiServer.ImportResult(paths.size(), 0, 0, List.of());

    try (RecordStore store = store(dir);
        UiServer server =
            new UiServer(store, "acct-alice", 0, TOKEN, home, dbConfig, JSON.createObjectNode(), null, importHandler)) {
      server.start();

      // GET / PUT /api/config
      HttpRequest putCfg =
          HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + "/api/config"))
              .header("Authorization", "Bearer " + TOKEN)
              .header("Content-Type", "application/json")
              .PUT(
                  HttpRequest.BodyPublishers.ofString(
                      "{\"recordThinking\":false,\"redact\":true,\"exclude\":[\"context/hook_success\"],\"localMcpServers\":[\"serena\"]}"))
              .build();
      HttpResponse<String> putResp = client.send(putCfg, HttpResponse.BodyHandlers.ofString());
      assertEquals(200, putResp.statusCode(), putResp.body());

      HttpRequest getCfg =
          HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + "/api/config"))
              .header("Authorization", "Bearer " + TOKEN)
              .build();
      JsonNode cfg = JSON.readTree(client.send(getCfg, HttpResponse.BodyHandlers.ofString()).body());
      assertFalse(cfg.path("recordThinking").asBoolean());
      assertEquals("context/hook_success", cfg.path("exclude").get(0).asText());
      assertEquals("serena", cfg.path("localMcpServers").get(0).asText());

      // POST /api/import
      HttpRequest impReq =
          HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + "/api/import"))
              .header("Authorization", "Bearer " + TOKEN)
              .header("Content-Type", "application/json")
              .POST(HttpRequest.BodyPublishers.ofString("{\"paths\":[\"/tmp/a.jsonl\"]}"))
              .build();
      JsonNode imp = JSON.readTree(client.send(impReq, HttpResponse.BodyHandlers.ofString()).body());
      assertEquals(1, imp.path("imported").asInt());

      // GET /api/network/summary
      HttpRequest netReq =
          HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + "/api/network/summary?days=0"))
              .header("Authorization", "Bearer " + TOKEN)
              .build();
      JsonNode net = JSON.readTree(client.send(netReq, HttpResponse.BodyHandlers.ofString()).body());
      assertEquals(1, net.path("sessionsScanned").asInt());

      // POST /api/sessions/delete-by-age (dryRun then delete)
      HttpRequest dryReq =
          HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + "/api/sessions/delete-by-age"))
              .header("Authorization", "Bearer " + TOKEN)
              .header("Content-Type", "application/json")
              .POST(HttpRequest.BodyPublishers.ofString("{\"before\":\"2026-10-10\",\"dryRun\":true}"))
              .build();
      JsonNode dry = JSON.readTree(client.send(dryReq, HttpResponse.BodyHandlers.ofString()).body());
      assertEquals(1, dry.path("count").asInt());
      assertEquals(0, dry.path("deletedSessions").asInt());

      HttpRequest delReq =
          HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + "/api/sessions/delete-by-age"))
              .header("Authorization", "Bearer " + TOKEN)
              .header("Content-Type", "application/json")
              .POST(HttpRequest.BodyPublishers.ofString("{\"before\":\"2026-10-10\",\"dryRun\":false}"))
              .build();
      JsonNode del = JSON.readTree(client.send(delReq, HttpResponse.BodyHandlers.ofString()).body());
      assertEquals(1, del.path("deletedSessions").asInt());

      // POST /api/maintenance/vacuum
      HttpRequest vacReq =
          HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + "/api/maintenance/vacuum"))
              .header("Authorization", "Bearer " + TOKEN)
              .POST(HttpRequest.BodyPublishers.noBody())
              .build();
      HttpResponse<String> vacResp = client.send(vacReq, HttpResponse.BodyHandlers.ofString());
      assertEquals(200, vacResp.statusCode(), vacResp.body());
      assertTrue(JSON.readTree(vacResp.body()).path("beforeBytes").asLong() > 0);
    }
  }

  @Test
  void databasePurgeSupportsDateRangeProjectFilterAllAccountsAndVacuum(@TempDir Path dir) throws Exception {
    Path home = Files.createDirectories(dir.resolve("home"));
    Files.createDirectories(home.resolve("spool"));
    Path dbConfig = home.resolve("database.properties");
    Path sqlite = dir.resolve("test.sqlite3");
    Files.writeString(
        dbConfig,
        "scalar.db.storage=jdbc\nscalar.db.contact_points=jdbc:sqlite:" + sqlite + "?busy_timeout=10000\n"
            + "scalar.db.username=\nscalar.db.password=\nscalar.db.transaction_manager=consensus-commit\n");

    try (RecordStore store = store(dir);
        UiServer server =
            new UiServer(store, "acct-alice", 0, TOKEN, home, dbConfig, JSON.createObjectNode())) {
      server.start();

      // Invalid date range (from > to) returns 400.
      HttpRequest badRange =
          HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + "/api/database/purge"))
              .header("Authorization", "Bearer " + TOKEN)
              .header("Content-Type", "application/json")
              .POST(HttpRequest.BodyPublishers.ofString("{\"scope\":\"date_range\",\"from\":\"2026-10-10\",\"to\":\"2026-10-05\",\"dryRun\":true}"))
              .build();
      assertEquals(400, client.send(badRange, HttpResponse.BodyHandlers.ofString()).statusCode());

      // Date range + project filter preview matches Alice's 2026-10-07 session in /work/app only.
      HttpRequest rangePreview =
          HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + "/api/database/purge"))
              .header("Authorization", "Bearer " + TOKEN)
              .header("Content-Type", "application/json")
              .POST(
                  HttpRequest.BodyPublishers.ofString(
                      "{\"scope\":\"date_range\",\"from\":\"2026-10-07\",\"to\":\"2026-10-07\",\"accountId\":\"*\",\"projectPath\":\"/work/app\",\"dryRun\":true}"))
              .build();
      JsonNode preview = JSON.readTree(client.send(rangePreview, HttpResponse.BodyHandlers.ofString()).body());
      assertEquals(1, preview.path("matchedSessions").asInt());
      assertEquals(SESSION, preview.path("sessions").get(0).path("sessionId").asText());
      assertEquals(0, preview.path("deletedSessions").asInt());

      // All-accounts full purge with vacuum deletes both Alice and Bob's sessions and runs VACUUM.
      HttpRequest fullPurge =
          HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + "/api/database/purge"))
              .header("Authorization", "Bearer " + TOKEN)
              .header("Content-Type", "application/json")
              .POST(HttpRequest.BodyPublishers.ofString("{\"scope\":\"all\",\"accountId\":\"*\",\"vacuum\":true,\"dryRun\":false}"))
              .build();
      HttpResponse<String> purgeResp = client.send(fullPurge, HttpResponse.BodyHandlers.ofString());
      assertEquals(200, purgeResp.statusCode(), purgeResp.body());
      JsonNode purged = JSON.readTree(purgeResp.body());
      assertEquals(2, purged.path("deletedSessions").asInt());
      assertTrue(purged.path("vacuumed").asBoolean());
      assertEquals(0, json(server, "/api/sessions?account=acct-alice").size());
      assertEquals(0, json(server, "/api/sessions?account=acct-bob").size());
    }
  }

  @Test
  void usageBySkillCombinesExplicitAttributionAndInferredTurnUsage(@TempDir Path dir) throws Exception {
    String sid = "55555555-2222-3333-4444-555555555555";
    try (RecordStore store = store(dir)) {
      Path transcript = dir.resolve(sid + ".jsonl");
      Files.writeString(
          transcript,
          String.join(
                  "\n",
                  // Turn 1: explicit attributionSkill on assistant message
                  "{\"type\":\"user\",\"timestamp\":\"2026-10-08T01:00:00.000Z\",\"promptSource\":\"typed\","
                      + "\"message\":{\"role\":\"user\",\"content\":\"review my prompts\"}}",
                  "{\"type\":\"assistant\",\"timestamp\":\"2026-10-08T01:00:05.000Z\",\"attributionSkill\":\"prompt-coach\","
                      + "\"message\":{\"id\":\"m-exp\",\"model\":\"claude-opus-5-5\",\"usage\":{\"input_tokens\":1000,\"output_tokens\":2000},"
                      + "\"content\":[{\"type\":\"text\",\"text\":\"done\"}]}}",
                  // Turn 2: inferred via Skill tool_use (no attributionSkill on follow-up message)
                  "{\"type\":\"user\",\"timestamp\":\"2026-10-08T01:01:00.000Z\",\"promptSource\":\"typed\","
                      + "\"message\":{\"role\":\"user\",\"content\":\"design a page\"}}",
                  "{\"type\":\"assistant\",\"timestamp\":\"2026-10-08T01:01:02.000Z\","
                      + "\"message\":{\"id\":\"m-call\",\"model\":\"claude-opus-5-5\",\"usage\":{\"input_tokens\":500,\"output_tokens\":300},"
                      + "\"content\":[{\"type\":\"tool_use\",\"id\":\"sk1\",\"name\":\"Skill\",\"input\":{\"skill\":\"hallmark\"}}]}}",
                  "{\"type\":\"user\",\"timestamp\":\"2026-10-08T01:01:03.000Z\",\"message\":{\"role\":\"user\",\"content\":["
                      + "{\"type\":\"tool_result\",\"tool_use_id\":\"sk1\",\"content\":\"loaded\"}]}}",
                  "{\"type\":\"assistant\",\"timestamp\":\"2026-10-08T01:01:10.000Z\","
                      + "\"message\":{\"id\":\"m-inf\",\"model\":\"claude-opus-5-5\",\"usage\":{\"input_tokens\":2000,\"output_tokens\":4000},"
                      + "\"content\":[{\"type\":\"text\",\"text\":\"designed\"}]}}",
                  // Turn 3: new plain human prompt clears inferred skill -> attributed to (none)
                  "{\"type\":\"user\",\"timestamp\":\"2026-10-08T01:02:00.000Z\",\"promptSource\":\"typed\","
                      + "\"message\":{\"role\":\"user\",\"content\":\"unrelated question\"}}",
                  "{\"type\":\"assistant\",\"timestamp\":\"2026-10-08T01:02:05.000Z\","
                      + "\"message\":{\"id\":\"m-plain\",\"model\":\"claude-opus-5-5\",\"usage\":{\"input_tokens\":100,\"output_tokens\":50},"
                      + "\"content\":[{\"type\":\"text\",\"text\":\"answer\"}]}}")
              + "\n");
      new Ingester(store, Redactor.standard(), Syncer.NONE, true, "host-1")
          .ingestSession(transcript, sid, new Account("acct-alice", null, null, "org-1", null, "env"));

      try (UiServer server = new UiServer(store, "acct-alice", 0, TOKEN)) {
        server.start();

        // Hybrid mode (default inferred=1)
        JsonNode hybrid = json(server, "/api/usage/by-skill?account=acct-alice&days=0");
        assertTrue(hybrid.path("includeInferred").asBoolean());
        java.util.Map<String, JsonNode> bySkill = new java.util.HashMap<>();
        hybrid.path("skills").forEach(row -> bySkill.put(row.path("skill").asText(), row));

        assertEquals(2000, bySkill.get("prompt-coach").path("outputTokens").asLong());
        assertEquals(1, bySkill.get("prompt-coach").path("attributedMessages").asLong());
        assertEquals(0, bySkill.get("prompt-coach").path("inferredMessages").asLong());
        assertTrue(bySkill.get("prompt-coach").path("estCostUsd").asDouble() > 0);

        assertEquals(4300, bySkill.get("hallmark").path("outputTokens").asLong());
        assertEquals(0, bySkill.get("hallmark").path("attributedMessages").asLong());
        assertEquals(2, bySkill.get("hallmark").path("inferredMessages").asLong());

        // Turn 3 + original store(dir) session land in (none)
        assertTrue(bySkill.get("(none)").path("outputTokens").asLong() >= 50);

        // Strict mode (inferred=0): hallmark is not inferred; only prompt-coach and (none) exist
        JsonNode strict = json(server, "/api/usage/by-skill?account=acct-alice&days=0&inferred=0");
        assertFalse(strict.path("includeInferred").asBoolean());
        java.util.Map<String, JsonNode> strictMap = new java.util.HashMap<>();
        strict.path("skills").forEach(row -> strictMap.put(row.path("skill").asText(), row));
        assertTrue(strictMap.containsKey("prompt-coach"));
        assertFalse(strictMap.containsKey("hallmark"));

        // The whole answer, row by row: what the skills cost, and the dearest first with (none) last.
        List<String> order = new java.util.ArrayList<>();
        hybrid.path("skills").forEach(row -> order.add(row.path("skill").asText()));
        assertEquals(List.of("hallmark", "prompt-coach", "(none)"), order);
        assertEquals(2, hybrid.path("sessionsScanned").asInt());
        JsonNode hallmark = bySkill.get("hallmark");
        assertEquals(1, hallmark.path("sessions").asInt());
        assertEquals(2, hallmark.path("messages").asLong());
        assertEquals(2500, hallmark.path("inputTokens").asLong());
        assertEquals(4300.0 / 2000, hallmark.path("estCostUsd").asDouble() / bySkill.get("prompt-coach").path("estCostUsd").asDouble(), 0.2);
        assertFalse(hallmark.path("hasUnpricedModel").asBoolean());
        assertEquals(java.time.Instant.parse("2026-10-08T01:01:10.000Z").toEpochMilli(), hallmark.path("lastAt").asLong());
      }
    }
  }

  @Test
  void extensionsAreListedWithWhatTheRecordingsShowOfThem(@TempDir Path dir) throws Exception {
    Path home = Files.createDirectories(dir.resolve("recorder"));
    Path claude = dir.resolve("user/.claude");
    Path shop = Files.createDirectories(dir.resolve("shop/.git")).getParent();
    for (String name : List.of("tidy", "idle")) {
      Files.createDirectories(claude.resolve("skills/" + name));
      Files.writeString(claude.resolve("skills/" + name + "/SKILL.md"), "---\ndescription: about " + name + "\n---\nbody");
    }
    Files.createDirectories(claude.resolve("rules"));
    Files.writeString(claude.resolve("rules/java.md"), "---\npaths: '*.java'\n---\nx");
    Files.createDirectories(shop.resolve(".claude/skills/pack"));
    Files.writeString(shop.resolve(".claude/skills/pack/SKILL.md"), "x");

    String sid = "77777777-2222-3333-4444-555555555555";
    try (RecordStore store = store(dir)) {
      Path transcript = dir.resolve(sid + ".jsonl");
      Files.writeString(
          transcript,
          String.join(
                  "\n",
                  "{\"type\":\"user\",\"timestamp\":\"2026-10-08T01:00:00.000Z\",\"cwd\":\"" + shop + "\",\"promptSource\":\"typed\","
                      + "\"message\":{\"role\":\"user\",\"content\":\"<command-name>/removed</command-name>\"}}",
                  "{\"type\":\"assistant\",\"timestamp\":\"2026-10-08T01:00:02.000Z\",\"message\":{\"id\":\"m1\",\"model\":\"claude-opus-5-5\","
                      + "\"usage\":{\"input_tokens\":5,\"output_tokens\":5},\"content\":[{\"type\":\"tool_use\",\"id\":\"t1\",\"name\":\"Skill\",\"input\":{\"skill\":\"tidy\"}}]}}",
                  "{\"type\":\"user\",\"isMeta\":true,\"timestamp\":\"2026-10-08T01:00:03.000Z\",\"message\":{\"role\":\"user\",\"content\":["
                      + "{\"type\":\"text\",\"text\":\"Base directory for this skill: " + claude.resolve("skills/tidy") + "\\n\\nbody\"}]}}",
                  "{\"type\":\"attachment\",\"timestamp\":\"2026-10-08T01:00:04.000Z\",\"attachment\":{\"type\":\"nested_memory\","
                      + "\"path\":\"" + claude.resolve("rules/java.md") + "\",\"content\":{\"isRule\":true}}}")
              + "\n");
      new Ingester(store, Redactor.standard(), Syncer.NONE, true, "host-1")
          .ingestSession(transcript, sid, new Account("acct-alice", null, null, "org-1", null, "env"));
      Path spool = Files.createDirectories(home.resolve("spool"));
      Files.writeString(spool.resolve("w.json"), "{\"session_id\":\"w\",\"ingest_requested_at\":\"2026-10-08T01:00:00Z\"}");
      Files.writeString(spool.resolve("new.ignored"), "");
      Path old = Files.writeString(spool.resolve("old.ignored"), "");
      Files.setLastModifiedTime(old, java.nio.file.attribute.FileTime.from(java.time.Instant.now().minus(java.time.Duration.ofDays(90))));
      int records = store.messages(sid).size();
      int sessions = store.sessions("acct-alice", 100).size();

      ExtensionReport.Places places = new ExtensionReport.Places(claude, dir.resolve("user"), dir.resolve("managed"));
      try (UiServer server = new UiServer(store, "acct-alice", 0, TOKEN, home, null, JSON.createObjectNode(), null, null, places)) {
        server.start();
        for (String path : List.of("/api/extensions", "/api/extensions/usage", "/api/extensions/detail?id=x")) {
          assertEquals(401, get(server, path, false).statusCode());
        }

        JsonNode list = json(server, "/api/extensions");
        assertTrue(list.path("notInstalledReason").isNull());
        java.util.Map<String, JsonNode> items = new java.util.HashMap<>();
        list.path("items").forEach(item -> items.put(item.path("name").asText(), item));
        assertEquals(java.util.Set.of("tidy", "idle", "java", "pack"), items.keySet());
        assertEquals("enabled", items.get("tidy").path("enabled").asText());
        assertEquals(shop.toString(), items.get("pack").path("project").asText());

        JsonNode usage = json(server, "/api/extensions/usage?days=0");
        JsonNode of = usage.path("usage");
        assertEquals(1, of.path(items.get("tidy").path("id").asText()).path("count").asInt());
        assertEquals(1, of.path(items.get("tidy").path("id").asText()).path("spent").path("inferredMessages").asInt());
        assertEquals("none", of.path(items.get("idle").path("id").asText()).path("usage").asText());
        assertEquals("loaded", of.path(items.get("java").path("id").asText()).path("usage").asText());
        assertEquals("removed", usage.path("items").get(0).path("name").asText());
        assertEquals("recorded", usage.path("items").get(0).path("installed").asText());
        assertTrue(usage.path("sessions").has(sid));
        assertEquals(1, usage.path("waiting").asInt());
        assertEquals(2, usage.path("deleted").asInt());
        assertEquals(1, json(server, "/api/extensions/usage?days=30").path("deleted").asInt());

        JsonNode detail = json(server, "/api/extensions/detail?id=" + items.get("java").path("id").asText());
        assertEquals("*.java", detail.path("appliesTo").get(0).asText());
        assertTrue(detail.path("body").asText().endsWith("x"));
        for (String id : List.of("unknown", claude.resolve("rules/java.md").toString(), "")) {
          assertEquals(
              404,
              get(server, "/api/extensions/detail?id=" + java.net.URLEncoder.encode(id, StandardCharsets.UTF_8), true).statusCode());
        }

        // What is no longer recorded cannot show that something was not used.
        Files.writeString(home.resolve("config.json"), "{\"exclude\":[\"tool_use\"]}");
        assertEquals(
            "undecidable",
            json(server, "/api/extensions/usage?days=0").path("usage").path(items.get("idle").path("id").asText()).path("usage").asText());

        JsonNode bobs = json(server, "/api/extensions?account=acct-bob");
        assertEquals("other_account", bobs.path("notInstalledReason").asText());
        assertEquals(0, bobs.path("items").size());
        JsonNode bobsUsage = json(server, "/api/extensions/usage?account=acct-bob&days=0");
        assertEquals("other_account", bobsUsage.path("notInstalledReason").asText());
        assertEquals(0, bobsUsage.path("items").size());
        assertEquals(0, bobsUsage.path("waiting").asInt());
        assertEquals(0, bobsUsage.path("deleted").asInt());
        assertEquals(
            404,
            get(server, "/api/extensions/detail?account=acct-bob&id=" + items.get("java").path("id").asText(), true).statusCode());
      }
      try (UiServer server = new UiServer(store, null, 0, TOKEN, home, null, JSON.createObjectNode(), null, null, places)) {
        server.start();
        JsonNode usage = json(server, "/api/extensions/usage?account=acct-alice&days=0");
        assertEquals("unknown_account", usage.path("notInstalledReason").asText());
        assertTrue(usage.path("items").size() > 0);
        usage.path("items").forEach(item -> assertFalse(item.has("installed") || item.has("enabled")));
        assertEquals(0, usage.path("waiting").asInt());
        assertEquals(0, usage.path("deleted").asInt());
      }
      assertEquals(records, store.messages(sid).size());
      assertEquals(sessions, store.sessions("acct-alice", 100).size());
    }
  }

  @Test
  void coachAnalyzeCountsPromptsMasksSecretsAndFlagsPatterns(@TempDir Path dir) throws Exception {
    Path home = Files.createDirectories(dir.resolve("home"));
    String sid = "66666666-2222-3333-4444-555555555555";
    try (RecordStore store = store(dir)) {
      Path transcript = dir.resolve(sid + ".jsonl");
      Files.writeString(
          transcript,
          String.join(
                  "\n",
                  "{\"type\":\"user\",\"timestamp\":\"2026-10-08T01:00:00.000Z\",\"promptSource\":\"typed\","
                      + "\"message\":{\"role\":\"user\",\"content\":\"いい感じに直して。エラーが出る\"}}",
                  "{\"type\":\"assistant\",\"timestamp\":\"2026-10-08T01:00:05.000Z\","
                      + "\"message\":{\"id\":\"m1\",\"model\":\"claude-opus-5-5\",\"usage\":{\"input_tokens\":100,\"output_tokens\":200},"
                      + "\"content\":[{\"type\":\"text\",\"text\":\"申し訳ありません、私の間違いでした。\"}]}}",
                  "{\"type\":\"user\",\"timestamp\":\"2026-10-08T01:01:00.000Z\",\"promptSource\":\"typed\","
                      + "\"message\":{\"role\":\"user\",\"content\":\"違う、このキー ghp_abcdefghijklmnopqrstuvwxyz123456 を使って\"}}")
              + "\n");
      new Ingester(store, Redactor.NONE, Syncer.NONE, true, "host-1")
          .ingestSession(transcript, sid, new Account("acct-alice", null, null, "org-1", null, "env"));

      try (UiServer server = new UiServer(store, "acct-alice", 0, TOKEN, home, null, JSON.createObjectNode())) {
        server.start();
        HttpRequest req =
            HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + "/api/coach/analyze"))
                .header("Authorization", "Bearer " + TOKEN)
                .header("Content-Type", "application/json")
                .POST(HttpRequest.BodyPublishers.ofString("{\"targetKind\":\"session\",\"sessionId\":\"" + sid + "\"}"))
                .build();
        HttpResponse<String> resp = client.send(req, HttpResponse.BodyHandlers.ofString());
        assertEquals(200, resp.statusCode(), resp.body());
        assertFalse(resp.body().contains("abcdefghijklmnopqrstuvwxyz123456"), "secret value must never appear unmasked");
        JsonNode analysis = JSON.readTree(resp.body());
        assertEquals(1, analysis.path("scope").path("sessionCount").asInt());
        assertEquals(2, analysis.path("scope").path("promptProfile").path("workPrompts").asInt());
        java.util.Set<String> types = new java.util.HashSet<>();
        analysis.path("patterns").forEach(p -> types.add(p.path("type").asText()));
        assertTrue(types.contains("secret-in-prompt"), types.toString());
        assertTrue(types.contains("vague-wording"), types.toString());
        assertTrue(types.contains("user-correction"), types.toString());
        assertTrue(types.contains("retraction"), types.toString());
      }
    }
  }

  @Test
  void theSetupIsAnalyzedForWhoeverHoldsTheToken(@TempDir Path dir) throws Exception {
    Path home = Files.createDirectories(dir.resolve("home"));
    ExtensionReport.Places places = new ExtensionReport.Places(dir.resolve("claude"), dir.resolve("user"), dir.resolve("managed"));
    try (RecordStore store = store(dir);
        UiServer server = new UiServer(store, "acct-alice", 0, TOKEN, home, null, JSON.createObjectNode(), null, null, places)) {
      server.start();
      URI uri = URI.create("http://127.0.0.1:" + server.port() + "/api/optimize/analyze");
      HttpRequest.Builder post = HttpRequest.newBuilder(uri).header("Content-Type", "application/json");
      HttpRequest without = post.copy().POST(HttpRequest.BodyPublishers.ofString("{}")).build();
      assertEquals(401, client.send(without, HttpResponse.BodyHandlers.ofString()).statusCode());
      post.header("Authorization", "Bearer " + TOKEN);
      HttpResponse<String> answer =
          client.send(post.copy().POST(HttpRequest.BodyPublishers.ofString("{\"days\":7}")).build(), HttpResponse.BodyHandlers.ofString());
      assertEquals(200, answer.statusCode(), answer.body());
      JsonNode analysis = JSON.readTree(answer.body());
      assertEquals(0, analysis.path("scope").path("sessions").asInt());
      assertTrue(analysis.path("setup").path("known").asBoolean());
      for (String body : List.of("{\"category\":\"nope\"}", "{\"target\":\"project\"}", "{\"since\":\"soon\"}", "{")) {
        HttpRequest request = post.copy().POST(HttpRequest.BodyPublishers.ofString(body)).build();
        assertEquals(400, client.send(request, HttpResponse.BodyHandlers.ofString()).statusCode(), body);
      }
    }
  }
}
