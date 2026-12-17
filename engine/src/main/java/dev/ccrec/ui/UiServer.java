package dev.ccrec.ui;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ArrayNode;
import com.fasterxml.jackson.databind.node.ObjectNode;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpServer;
import dev.ccrec.cli.IngestLock;
import dev.ccrec.cli.PromptCoachAnalyzer;
import dev.ccrec.cli.SessionMarkdown;
import dev.ccrec.cli.SessionSummary;
import dev.ccrec.cli.SkillUsage;
import dev.ccrec.cli.SpoolQueue;
import dev.ccrec.cli.SummaryCache;
import dev.ccrec.extensions.ExtensionReport;
import dev.ccrec.extensions.ExtensionUsage;
import dev.ccrec.model.Account;
import dev.ccrec.model.MessageRecord;
import dev.ccrec.model.SessionRecord;
import dev.ccrec.model.UsageRecord;
import dev.ccrec.net.NetworkUse;
import dev.ccrec.optimize.SetupOptimizer;
import dev.ccrec.store.RecordStore;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.URLDecoder;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.util.Arrays;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.TreeSet;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.locks.Lock;
import java.util.concurrent.locks.ReentrantLock;
import java.util.function.Supplier;

/**
 * The browser UI: a few static files and a JSON API over a {@link RecordStore}, for the person at
 * this machine only.
 *
 * <p>It reads, with one exception: sessions can be deleted from it, as from the command line.
 *
 * <p>What is recorded includes source code and whatever credentials slipped past the redactor, and
 * a browser is where other people's pages run. So the server listens on the loopback address alone,
 * answers only to the {@code Host} it was started as (a page elsewhere cannot reach it by pointing a
 * name of its own at 127.0.0.1), and wants the token of this run on every request: handed over once
 * in the URL the launcher opens, kept from then on in a cookie no other site's request carries.
 */
public final class UiServer implements AutoCloseable {

  private static final ObjectMapper JSON = new ObjectMapper();
  private static final int PAGE_RECORDS = 500;
  private static final int MAX_SESSIONS = 1000;
  /** What a list row shows of a record's text; the whole text is fetched when the row is opened. */
  private static final int LISTED_CHARS = 300;
  private static final int LOG_LINES = 60;
  private static final int MAX_BODY_BYTES = 64 * 1024;
  private static final int MAX_DELETED_AT_ONCE = 50;
  /** An ingest takes seconds; a click should not wait for a minute as a hook's ingest would. */
  private static final long LOCK_WAIT_MILLIS = 10_000;

  private static final Map<String, String> STATIC =
      Map.of(
          "/", "index.html",
          "/app.js", "app.js",
          "/render.js", "render.js",
          "/app.css", "app.css",
          "/icon.svg", "icon.svg",
          "/icon-32.png", "icon-32.png",
          "/icon-180.png", "icon-180.png",
          "/favicon.ico", "favicon.ico");
  private static final Map<String, String> CONTENT_TYPES =
      Map.of(
          "html", "text/html; charset=utf-8",
          "js", "text/javascript; charset=utf-8",
          "css", "text/css; charset=utf-8",
          "svg", "image/svg+xml",
          "png", "image/png",
          "ico", "image/x-icon");

  public record IngestResult(int ingested, int failed, int waiting) {}

  public record ImportResult(int imported, int skipped, int failed, List<String> errors) {}

  @FunctionalInterface
  public interface IngestHandler {
    IngestResult ingest(String sessionId) throws IOException;
  }

  @FunctionalInterface
  public interface ImportHandler {
    ImportResult importPaths(List<String> paths) throws IOException;
  }

  private final RecordStore store;
  private final String currentAccountId;
  private final String token;
  private final Path home;
  private final Path config;
  private final JsonNode launcher;
  private final IngestHandler ingestHandler;
  private final ImportHandler importHandler;
  private final ExtensionReport extensionReport;
  private final ExtensionReport.Places places;
  private final Lock wholeHistory = new ReentrantLock(true);
  private final long startedAtMs = System.currentTimeMillis();
  private final HttpServer server;
  private final ExecutorService workers =
      Executors.newCachedThreadPool(
          r -> {
            Thread t = new Thread(r, "ccrec-ui-worker");
            t.setDaemon(true);
            return t;
          });
  private final Set<OutputStream> eventSubscribers = java.util.concurrent.ConcurrentHashMap.newKeySet();
  private volatile boolean closed = false;
  private final Map<String, Optional<NetworkUse.Use>> networkUses = new java.util.concurrent.ConcurrentHashMap<>();

  /**
   * @param currentAccountId the account of whoever started the UI, which it opens on; may be null
   * @param port the port to listen on, or 0 for any free one
   */
  public UiServer(RecordStore store, String currentAccountId, int port, String token) throws IOException {
    this(store, currentAccountId, port, token, null, null, JSON.createObjectNode());
  }

  /**
   * @param home the recorder's home, whose queue, log and settings the status page shows; may be null
   * @param config the ScalarDB configuration in use; may be null
   * @param launcher what the launcher says of itself: its version, whether the hooks are installed
   */
  public UiServer(
      RecordStore store, String currentAccountId, int port, String token, Path home, Path config, JsonNode launcher)
      throws IOException {
    this(store, currentAccountId, port, token, home, config, launcher, null);
  }

  public UiServer(
      RecordStore store,
      String currentAccountId,
      int port,
      String token,
      Path home,
      Path config,
      JsonNode launcher,
      IngestHandler ingestHandler)
      throws IOException {
    this(store, currentAccountId, port, token, home, config, launcher, ingestHandler, null);
  }

  public UiServer(
      RecordStore store,
      String currentAccountId,
      int port,
      String token,
      Path home,
      Path config,
      JsonNode launcher,
      IngestHandler ingestHandler,
      ImportHandler importHandler)
      throws IOException {
    this(
        store, currentAccountId, port, token, home, config, launcher, ingestHandler, importHandler,
        ExtensionReport.Places.ofThisMachine());
  }

  /** @param places where to look for Claude Code's extensions */
  UiServer(
      RecordStore store,
      String currentAccountId,
      int port,
      String token,
      Path home,
      Path config,
      JsonNode launcher,
      IngestHandler ingestHandler,
      ImportHandler importHandler,
      ExtensionReport.Places places)
      throws IOException {
    this.extensionReport = new ExtensionReport(places);
    this.places = places;
    this.store = store;
    this.currentAccountId = currentAccountId;
    this.token = token;
    this.home = home;
    this.config = config;
    this.launcher = launcher;
    this.ingestHandler = ingestHandler;
    this.importHandler = importHandler;
    this.server = HttpServer.create(new InetSocketAddress(InetAddress.getLoopbackAddress(), port), 0);
    server.createContext("/", this::handle);
    server.setExecutor(workers);
  }

  public void start() {
    server.start();
  }

  public int port() {
    return server.getAddress().getPort();
  }

  /** The address to open: it carries the token, once. */
  public String url() {
    return "http://127.0.0.1:" + port() + "/?token=" + token;
  }

  @Override
  public void close() {
    closed = true;
    for (OutputStream out : eventSubscribers) {
      try {
        out.close();
      } catch (IOException ignored) {
        // Already closed.
      }
    }
    eventSubscribers.clear();
    server.stop(0);
    workers.shutdownNow();
  }

  /** Broadcasts an SSE event to all connected native app subscribers. */
  public void emitEvent(String type, ObjectNode payload) {
    if (eventSubscribers.isEmpty()) {
      return;
    }
    try {
      String frame = "event: " + type + "\ndata: " + JSON.writeValueAsString(payload) + "\n\n";
      byte[] bytes = frame.getBytes(StandardCharsets.UTF_8);
      for (OutputStream out : eventSubscribers) {
        try {
          synchronized (out) {
            out.write(bytes);
            out.flush();
          }
        } catch (IOException e) {
          eventSubscribers.remove(out);
        }
      }
    } catch (IOException ignored) {
      // Serialization of ObjectNode cannot fail in practice.
    }
  }

  private String cookieName() {
    return "ccrec_ui_" + port();
  }

  // ---- every request --------------------------------------------------------------------------

  private void handle(HttpExchange exchange) throws IOException {
    try (exchange) {
      exchange.getResponseHeaders().set("X-Content-Type-Options", "nosniff");
      exchange.getResponseHeaders().set("Referrer-Policy", "no-referrer");
      exchange.getResponseHeaders().set("Cache-Control", "no-store");
      exchange
          .getResponseHeaders()
          .set("Content-Security-Policy", "default-src 'self'; frame-ancestors 'none'; base-uri 'none'");
      String host = exchange.getRequestHeaders().getFirst("Host");
      if (!Set.of("127.0.0.1:" + port(), "localhost:" + port()).contains(host)) {
        text(exchange, 403, "ccrec ui answers only as 127.0.0.1:" + port());
        return;
      }
      String path = exchange.getRequestURI().getPath();
      Map<String, String> query = query(exchange.getRequestURI().getRawQuery());
      if (path.equals("/") && same(query.get("token"))) {
        // The token leaves the address bar, and the history, for a cookie only this site is sent.
        exchange
            .getResponseHeaders()
            .set("Set-Cookie", cookieName() + "=" + token + "; Path=/; HttpOnly; SameSite=Strict");
        exchange.getResponseHeaders().set("Location", "/");
        exchange.sendResponseHeaders(302, -1);
        return;
      }
      boolean bearerAuth = same(bearer(exchange));
      boolean cookieAuth = !bearerAuth && same(cookie(exchange));
      if (!bearerAuth && !cookieAuth) {
        text(exchange, 401, "Open the address that \"ccrec ui\" printed: it carries this run's token.");
        return;
      }
      String method = exchange.getRequestMethod();
      if (method.equals("POST") && path.equals("/api/sessions/delete")) {
        delete(exchange, bearerAuth);
        return;
      }
      if (method.equals("POST") && path.equals("/api/sessions/delete-by-age")) {
        deleteByAge(exchange, bearerAuth);
        return;
      }
      if (method.equals("POST") && path.equals("/api/database/purge")) {
        purgeDatabase(exchange, bearerAuth);
        return;
      }
      if (method.equals("POST") && path.equals("/api/ingest")) {
        triggerIngest(exchange, query, bearerAuth);
        return;
      }
      if (method.equals("POST") && path.equals("/api/import")) {
        triggerImport(exchange, bearerAuth);
        return;
      }
      if (method.equals("PUT") && path.equals("/api/config")) {
        putConfig(exchange, bearerAuth);
        return;
      }
      if (method.equals("POST") && path.equals("/api/maintenance/vacuum")) {
        vacuum(exchange, bearerAuth);
        return;
      }
      if (method.equals("POST") && path.equals("/api/coach/analyze")) {
        coachAnalyze(exchange, bearerAuth);
        return;
      }
      if (method.equals("POST") && path.equals("/api/optimize/analyze")) {
        optimizeAnalyze(exchange, bearerAuth);
        return;
      }
      if (!method.equals("GET")) {
        text(exchange, 405, "GET only");
        return;
      }
      if (path.equals("/api/events")) {
        events(exchange);
        return;
      }
      if (STATIC.containsKey(path)) {
        resource(exchange, STATIC.get(path));
      } else if (path.startsWith("/api/")) {
        api(exchange, path.substring("/api/".length()), query);
      } else {
        text(exchange, 404, "not found");
      }
    } catch (RuntimeException e) {
      System.err.println("ccrec ui: " + exchange.getRequestURI().getPath() + ": " + e);
      try {
        json(exchange, 500, JSON.createObjectNode().put("error", String.valueOf(e.getMessage())));
      } catch (IOException | RuntimeException alreadyAnswered) {
        // The response had begun; the connection closes on it.
      }
    }
  }

  private boolean same(String given) {
    return given != null
        && MessageDigest.isEqual(given.getBytes(StandardCharsets.UTF_8), token.getBytes(StandardCharsets.UTF_8));
  }

  private String bearer(HttpExchange exchange) {
    String auth = exchange.getRequestHeaders().getFirst("Authorization");
    if (auth != null && auth.startsWith("Bearer ")) {
      return auth.substring("Bearer ".length()).strip();
    }
    return null;
  }

  private String cookie(HttpExchange exchange) {
    for (String header : exchange.getRequestHeaders().getOrDefault("Cookie", List.of())) {
      for (String pair : header.split(";")) {
        String[] nameValue = pair.strip().split("=", 2);
        if (nameValue.length == 2 && nameValue[0].equals(cookieName())) {
          return nameValue[1];
        }
      }
    }
    return null;
  }

  private static Map<String, String> query(String raw) {
    Map<String, String> query = new HashMap<>();
    if (raw != null) {
      for (String pair : raw.split("&")) {
        String[] nameValue = pair.split("=", 2);
        query.put(decode(nameValue[0]), nameValue.length == 2 ? decode(nameValue[1]) : "");
      }
    }
    return query;
  }

  private static String decode(String value) {
    return URLDecoder.decode(value, StandardCharsets.UTF_8);
  }

  // ---- the one request that changes anything ------------------------------------------------

  /**
   * Deletes the sessions named in the body, as {@code ccrec delete} does. Beyond the token, the
   * request has to be one only this page's script can make: JSON, with a header of ours, from our
   * own origin — a form on another site can send none of the three.
   */
  private boolean mutationAllowed(HttpExchange exchange, boolean bearerAuth) {
    String origin = exchange.getRequestHeaders().getFirst("Origin");
    boolean badOrigin =
        origin != null && !Set.of("http://127.0.0.1:" + port(), "http://localhost:" + port()).contains(origin);
    if (badOrigin) {
      return false;
    }
    if (bearerAuth) {
      return true;
    }
    String contentType = String.valueOf(exchange.getRequestHeaders().getFirst("Content-Type"));
    return "1".equals(exchange.getRequestHeaders().getFirst("X-Ccrec-Ui"))
        && contentType.startsWith("application/json");
  }

  private void delete(HttpExchange exchange, boolean bearerAuth) throws IOException {
    if (!mutationAllowed(exchange, bearerAuth)) {
      json(exchange, 403, JSON.createObjectNode().put("error", "not a request from the ccrec ui page"));
      return;
    }
    if (home == null) {
      json(exchange, 409, JSON.createObjectNode().put("error", "this server was started without a home to lock"));
      return;
    }
    JsonNode body;
    try {
      body = JSON.readTree(exchange.getRequestBody().readNBytes(MAX_BODY_BYTES));
    } catch (com.fasterxml.jackson.core.JsonProcessingException e) {
      body = null;
    }
    List<String> sessionIds = new java.util.ArrayList<>();
    if (body != null) {
      body.path("sessionIds").forEach(id -> sessionIds.add(id.asText()));
    }
    if (sessionIds.isEmpty() || sessionIds.size() > MAX_DELETED_AT_ONCE || sessionIds.stream().anyMatch(String::isBlank)) {
      json(exchange, 400, JSON.createObjectNode().put("error", "sessionIds: 1 to " + MAX_DELETED_AT_ONCE + " session ids"));
      return;
    }
    ObjectNode answer = JSON.createObjectNode();
    ArrayNode deleted = answer.putArray("deleted");
    // One deletion at a time in this process; the file lock keeps the other processes out.
    synchronized (this) {
      try (java.nio.channels.FileChannel channel = IngestLock.open(home);
          java.nio.channels.FileLock lock = IngestLock.acquire(channel, LOCK_WAIT_MILLIS)) {
        if (lock == null) {
          json(exchange, 409, JSON.createObjectNode().put("error", "another ccrec process is writing; try again"));
          return;
        }
        store.buildUsageIfMissing();
        String hostId = launcher.path("hostId").isTextual() ? launcher.path("hostId").asText() : null;
        for (Map.Entry<String, RecordStore.Deleted> entry : store.deleteSessions(sessionIds, null, hostId).entrySet()) {
          ObjectNode node = deleted.addObject();
          node.put("sessionId", entry.getKey());
          node.put("found", entry.getValue().anything());
          node.put("records", entry.getValue().messages());
          node.put("contents", entry.getValue().contents());
          if (entry.getValue().anything()) {
            // Named, as on the command line: the hooks are told to leave it alone from here on.
            SpoolQueue.forget(home.resolve("spool"), entry.getKey(), true);
          }
        }
        SummaryCache.write(home, store, currentAccountId);
      }
    }
    emitEvent("session_deleted", answer);
    json(exchange, 200, answer);
  }

  /** Bulk delete sessions older than a cutoff date/age, with optional dryRun preview. */
  private void deleteByAge(HttpExchange exchange, boolean bearerAuth) throws IOException {
    if (!mutationAllowed(exchange, bearerAuth)) {
      json(exchange, 403, JSON.createObjectNode().put("error", "not an authorized mutation request"));
      return;
    }
    if (home == null) {
      json(exchange, 409, JSON.createObjectNode().put("error", "this server was started without a home to lock"));
      return;
    }
    JsonNode body;
    try {
      body = JSON.readTree(exchange.getRequestBody().readNBytes(MAX_BODY_BYTES));
    } catch (com.fasterxml.jackson.core.JsonProcessingException e) {
      json(exchange, 400, JSON.createObjectNode().put("error", "invalid JSON body"));
      return;
    }
    if (body == null) {
      json(exchange, 400, JSON.createObjectNode().put("error", "missing request body"));
      return;
    }
    java.time.Instant cutoff;
    if (body.hasNonNull("olderThanDays")) {
      int days = body.path("olderThanDays").asInt(-1);
      if (days < 1 || days > 36500) {
        json(exchange, 400, JSON.createObjectNode().put("error", "olderThanDays must be between 1 and 36500"));
        return;
      }
      cutoff = java.time.Instant.now().minus(java.time.Duration.ofDays(days));
    } else if (body.path("before").isTextual() && !body.path("before").asText().isBlank()) {
      String raw = body.path("before").asText().strip();
      try {
        cutoff = java.time.LocalDate.parse(raw).atStartOfDay(java.time.ZoneId.systemDefault()).toInstant();
      } catch (java.time.format.DateTimeParseException notDate) {
        try {
          cutoff = java.time.Instant.parse(raw);
        } catch (java.time.format.DateTimeParseException e) {
          json(exchange, 400, JSON.createObjectNode().put("error", "before must be yyyy-mm-dd or ISO-8601 instant"));
          return;
        }
      }
    } else {
      json(exchange, 400, JSON.createObjectNode().put("error", "specify olderThanDays or before"));
      return;
    }

    boolean dryRun = body.path("dryRun").asBoolean(true);
    String accountId =
        body.path("accountId").isTextual() && !body.path("accountId").asText().isBlank()
            ? body.path("accountId").asText()
            : currentAccountId;
    if (accountId == null || accountId.isBlank()) {
      json(exchange, 400, JSON.createObjectNode().put("error", "accountId is required"));
      return;
    }

    List<SessionRecord> matching = new java.util.ArrayList<>();
    for (SessionRecord s : store.sessions(accountId, Integer.MAX_VALUE)) {
      long lastActivity = s.endedAt() != null ? s.endedAt() : s.startedAt();
      if (lastActivity < cutoff.toEpochMilli()) {
        matching.add(s);
      }
    }
    ObjectNode answer = JSON.createObjectNode();
    answer.put("dryRun", dryRun);
    answer.put("cutoff", cutoff.toString());
    answer.put("count", matching.size());
    ArrayNode items = answer.putArray("sessions");
    for (SessionRecord s : matching) {
      ObjectNode row = items.addObject();
      row.put("sessionId", s.sessionId());
      row.put("title", s.title());
      row.put("projectPath", s.projectPath());
      row.put("lastActivityAt", s.endedAt() != null ? s.endedAt() : s.startedAt());
    }
    if (dryRun || matching.isEmpty()) {
      answer.put("deletedSessions", 0);
      answer.put("deletedRecords", 0);
      answer.put("deletedContents", 0);
      json(exchange, 200, answer);
      return;
    }

    int deletedSessions = 0;
    long deletedRecords = 0;
    long deletedContents = 0;
    List<String> ids = matching.stream().map(SessionRecord::sessionId).toList();
    synchronized (this) {
      try (java.nio.channels.FileChannel channel = IngestLock.open(home);
          java.nio.channels.FileLock lock = IngestLock.acquire(channel, LOCK_WAIT_MILLIS)) {
        if (lock == null) {
          json(exchange, 409, JSON.createObjectNode().put("error", "another ccrec process is writing; try again"));
          return;
        }
        store.buildUsageIfMissing();
        String hostId = launcher.path("hostId").isTextual() ? launcher.path("hostId").asText() : null;
        for (int from = 0; from < ids.size(); from += MAX_DELETED_AT_ONCE) {
          List<String> group = ids.subList(from, Math.min(from + MAX_DELETED_AT_ONCE, ids.size()));
          for (Map.Entry<String, RecordStore.Deleted> entry : store.deleteSessions(group, accountId, hostId).entrySet()) {
            if (entry.getValue().anything()) {
              deletedSessions++;
              deletedRecords += entry.getValue().messages();
              deletedContents += entry.getValue().contents();
              SpoolQueue.forget(home.resolve("spool"), entry.getKey(), false);
            }
          }
        }
        SummaryCache.write(home, store, accountId);
      }
    }
    answer.put("deletedSessions", deletedSessions);
    answer.put("deletedRecords", deletedRecords);
    answer.put("deletedContents", deletedContents);
    emitEvent("session_deleted", answer);
    json(exchange, 200, answer);
  }

  /**
   * Flexible database purge endpoint supporting scope ({@code older_than}, {@code date_range},
   * {@code all}), optional account filter ({@code "*"} or omitted for all accounts), optional
   * project filter, dry-run preview, and optional post-purge SQLite VACUUM.
   */
  private void purgeDatabase(HttpExchange exchange, boolean bearerAuth) throws IOException {
    if (!mutationAllowed(exchange, bearerAuth)) {
      json(exchange, 403, JSON.createObjectNode().put("error", "not an authorized mutation request"));
      return;
    }
    if (home == null) {
      json(exchange, 409, JSON.createObjectNode().put("error", "this server was started without a home to lock"));
      return;
    }
    JsonNode body;
    try {
      body = JSON.readTree(exchange.getRequestBody().readNBytes(MAX_BODY_BYTES));
    } catch (com.fasterxml.jackson.core.JsonProcessingException e) {
      json(exchange, 400, JSON.createObjectNode().put("error", "invalid JSON body"));
      return;
    }
    if (body == null || !body.isObject()) {
      json(exchange, 400, JSON.createObjectNode().put("error", "missing request body"));
      return;
    }

    String scope = body.path("scope").asText("older_than");
    if (!Set.of("older_than", "date_range", "all").contains(scope)) {
      json(exchange, 400, JSON.createObjectNode().put("error", "scope must be older_than, date_range, or all"));
      return;
    }

    java.time.ZoneId zone = java.time.ZoneId.systemDefault();
    Long fromMs = null;
    Long toExclusiveMs = null;

    if (scope.equals("older_than")) {
      int days = body.path("olderThanDays").asInt(-1);
      if (days < 1 || days > 36500) {
        json(exchange, 400, JSON.createObjectNode().put("error", "olderThanDays must be between 1 and 36500"));
        return;
      }
      toExclusiveMs = java.time.Instant.now().minus(java.time.Duration.ofDays(days)).toEpochMilli();
    } else if (scope.equals("date_range")) {
      String rawFrom = body.path("from").isTextual() ? body.path("from").asText().strip() : "";
      String rawTo = body.path("to").isTextual() ? body.path("to").asText().strip() : "";
      if (rawFrom.isEmpty() && rawTo.isEmpty()) {
        json(exchange, 400, JSON.createObjectNode().put("error", "date_range requires at least one of from or to"));
        return;
      }
      if (!rawFrom.isEmpty()) {
        try {
          fromMs = parseRangeBound(rawFrom, zone, false);
        } catch (IllegalArgumentException e) {
          json(exchange, 400, JSON.createObjectNode().put("error", "invalid from date: " + rawFrom));
          return;
        }
      }
      if (!rawTo.isEmpty()) {
        try {
          toExclusiveMs = parseRangeBound(rawTo, zone, true);
        } catch (IllegalArgumentException e) {
          json(exchange, 400, JSON.createObjectNode().put("error", "invalid to date: " + rawTo));
          return;
        }
      }
      if (fromMs != null && toExclusiveMs != null && fromMs >= toExclusiveMs) {
        json(exchange, 400, JSON.createObjectNode().put("error", "from date must not be after to date"));
        return;
      }
    }

    boolean dryRun = body.path("dryRun").asBoolean(true);
    boolean runVacuum = body.path("vacuum").asBoolean(false);
    String requestedAccount = body.path("accountId").isTextual() ? body.path("accountId").asText().strip() : "";
    String projectFilter = body.path("projectPath").isTextual() ? body.path("projectPath").asText().strip() : "";

    List<String> targetAccounts = new java.util.ArrayList<>();
    if (requestedAccount.isEmpty() || requestedAccount.equals("*")) {
      for (Account acc : store.accounts()) {
        targetAccounts.add(acc.accountId());
      }
    } else {
      targetAccounts.add(requestedAccount);
    }

    Map<String, List<SessionRecord>> matchedByAccount = new java.util.LinkedHashMap<>();
    List<SessionRecord> allMatched = new java.util.ArrayList<>();
    for (String accId : targetAccounts) {
      List<SessionRecord> hits = new java.util.ArrayList<>();
      for (SessionRecord s : store.sessions(accId, Integer.MAX_VALUE)) {
        long lastActivity = s.endedAt() != null ? s.endedAt() : s.startedAt();
        if (fromMs != null && lastActivity < fromMs) {
          continue;
        }
        if (toExclusiveMs != null && lastActivity >= toExclusiveMs) {
          continue;
        }
        if (!projectFilter.isEmpty()) {
          String sp = s.projectPath() == null ? "" : s.projectPath();
          if (projectFilter.equals("(no project)")) {
            if (!sp.isEmpty()) {
              continue;
            }
          } else if (!sp.equals(projectFilter)) {
            continue;
          }
        }
        hits.add(s);
        allMatched.add(s);
      }
      if (!hits.isEmpty()) {
        matchedByAccount.put(accId, hits);
      }
    }
    allMatched.sort(
        java.util.Comparator.comparingLong((SessionRecord s) -> s.endedAt() != null ? s.endedAt() : s.startedAt())
            .reversed());

    String sqliteUrl = sqliteJdbcUrl();
    Path sqlitePath = sqliteFilePath(sqliteUrl);
    long beforeBytes = sqlitePath != null && Files.isRegularFile(sqlitePath) ? Files.size(sqlitePath) : 0;

    ObjectNode answer = JSON.createObjectNode();
    answer.put("dryRun", dryRun);
    answer.put("scope", scope);
    answer.put("matchedSessions", allMatched.size());
    ArrayNode items = answer.putArray("sessions");
    for (SessionRecord s : allMatched) {
      ObjectNode row = items.addObject();
      row.put("sessionId", s.sessionId());
      row.put("accountId", s.accountId());
      row.put("title", s.title());
      row.put("projectPath", s.projectPath());
      row.put("startedAt", s.startedAt());
      row.put("lastActivityAt", s.endedAt() != null ? s.endedAt() : s.startedAt());
    }

    if (dryRun || allMatched.isEmpty()) {
      answer.put("deletedSessions", 0);
      answer.put("deletedRecords", 0);
      answer.put("deletedContents", 0);
      answer.put("vacuumed", false);
      answer.put("beforeBytes", beforeBytes);
      answer.put("afterBytes", beforeBytes);
      answer.put("reclaimedBytes", 0);
      json(exchange, 200, answer);
      return;
    }

    int deletedSessions = 0;
    long deletedRecords = 0;
    long deletedContents = 0;
    boolean vacuumed = false;
    synchronized (this) {
      try (java.nio.channels.FileChannel channel = IngestLock.open(home);
          java.nio.channels.FileLock lock = IngestLock.acquire(channel, LOCK_WAIT_MILLIS)) {
        if (lock == null) {
          json(exchange, 409, JSON.createObjectNode().put("error", "another ccrec process is writing; try again"));
          return;
        }
        store.buildUsageIfMissing();
        String hostId = launcher.path("hostId").isTextual() ? launcher.path("hostId").asText() : null;
        for (Map.Entry<String, List<SessionRecord>> entry : matchedByAccount.entrySet()) {
          String accId = entry.getKey();
          List<String> ids = entry.getValue().stream().map(SessionRecord::sessionId).toList();
          for (int from = 0; from < ids.size(); from += MAX_DELETED_AT_ONCE) {
            List<String> group = ids.subList(from, Math.min(from + MAX_DELETED_AT_ONCE, ids.size()));
            for (Map.Entry<String, RecordStore.Deleted> res : store.deleteSessions(group, accId, hostId).entrySet()) {
              if (res.getValue().anything()) {
                deletedSessions++;
                deletedRecords += res.getValue().messages();
                deletedContents += res.getValue().contents();
                SpoolQueue.forget(home.resolve("spool"), res.getKey(), false);
              }
            }
          }
        }
        if (runVacuum && sqliteUrl != null) {
          try (java.sql.Connection conn = java.sql.DriverManager.getConnection(sqliteUrl);
              java.sql.Statement st = conn.createStatement()) {
            st.execute("VACUUM");
            vacuumed = true;
          } catch (java.sql.SQLException ignored) {
            // Non-fatal: deletions already succeeded.
          }
        }
        SummaryCache.write(home, store, currentAccountId);
      }
    }
    long afterBytes = sqlitePath != null && Files.isRegularFile(sqlitePath) ? Files.size(sqlitePath) : 0;
    answer.put("deletedSessions", deletedSessions);
    answer.put("deletedRecords", deletedRecords);
    answer.put("deletedContents", deletedContents);
    answer.put("vacuumed", vacuumed);
    answer.put("beforeBytes", beforeBytes);
    answer.put("afterBytes", afterBytes);
    answer.put("reclaimedBytes", Math.max(0, beforeBytes - afterBytes));
    emitEvent("session_deleted", answer);
    json(exchange, 200, answer);
  }

  private static long parseRangeBound(String raw, java.time.ZoneId zone, boolean inclusiveEndOfDay) {
    try {
      java.time.LocalDate date = java.time.LocalDate.parse(raw);
      return (inclusiveEndOfDay ? date.plusDays(1) : date).atStartOfDay(zone).toInstant().toEpochMilli();
    } catch (java.time.format.DateTimeParseException notDate) {
      try {
        return java.time.Instant.parse(raw).toEpochMilli();
      } catch (java.time.format.DateTimeParseException e) {
        throw new IllegalArgumentException(e);
      }
    }
  }

  private String sqliteJdbcUrl() throws IOException {
    if (config == null || !Files.isRegularFile(config)) {
      return null;
    }
    java.util.Properties properties = new java.util.Properties();
    try (InputStream in = Files.newInputStream(config)) {
      properties.load(in);
    }
    String url = properties.getProperty("scalar.db.contact_points", "");
    return url.startsWith("jdbc:sqlite:") ? url : null;
  }

  private static Path sqliteFilePath(String sqliteUrl) {
    if (sqliteUrl == null || !sqliteUrl.startsWith("jdbc:sqlite:")) {
      return null;
    }
    String pathStr = sqliteUrl.substring("jdbc:sqlite:".length());
    int q = pathStr.indexOf('?');
    if (q >= 0) {
      pathStr = pathStr.substring(0, q);
    }
    return pathStr.isEmpty() ? null : Path.of(pathStr);
  }

  /** Triggers an immediate ingest of queued sessions (used by the native app and hook notifications). */
  private void triggerIngest(HttpExchange exchange, Map<String, String> query, boolean bearerAuth) throws IOException {
    if (!mutationAllowed(exchange, bearerAuth)) {
      json(exchange, 403, JSON.createObjectNode().put("error", "not an authorized mutation request"));
      return;
    }
    if (ingestHandler == null) {
      json(exchange, 501, JSON.createObjectNode().put("error", "ingest is not enabled on this server"));
      return;
    }
    String sessionId = query.get("session");
    byte[] rawBody = exchange.getRequestBody().readNBytes(MAX_BODY_BYTES);
    if ((sessionId == null || sessionId.isBlank()) && rawBody.length > 0) {
      try {
        JsonNode body = JSON.readTree(rawBody);
        if (body != null && body.path("sessionId").isTextual()) {
          sessionId = body.path("sessionId").asText();
        }
      } catch (com.fasterxml.jackson.core.JsonProcessingException e) {
        json(exchange, 400, JSON.createObjectNode().put("error", "invalid JSON body"));
        return;
      }
    }
    if (sessionId != null && sessionId.isBlank()) {
      sessionId = null;
    }
    emitEvent("ingest_started", JSON.createObjectNode().put("sessionId", sessionId == null ? "" : sessionId));
    IngestResult result;
    synchronized (this) {
      result = ingestHandler.ingest(sessionId);
    }
    ObjectNode answer = JSON.createObjectNode();
    answer.put("ingested", result.ingested());
    answer.put("failed", result.failed());
    answer.put("waiting", result.waiting());
    emitEvent("ingest_finished", answer);
    if (result.ingested() > 0) {
      emitEvent("session_updated", answer);
    }
    json(exchange, 200, answer);
  }

  /** Imports transcript JSONL files or directories into the store. */
  private void triggerImport(HttpExchange exchange, boolean bearerAuth) throws IOException {
    if (!mutationAllowed(exchange, bearerAuth)) {
      json(exchange, 403, JSON.createObjectNode().put("error", "not an authorized mutation request"));
      return;
    }
    if (importHandler == null) {
      json(exchange, 501, JSON.createObjectNode().put("error", "import is not enabled on this server"));
      return;
    }
    JsonNode body;
    try {
      body = JSON.readTree(exchange.getRequestBody().readNBytes(MAX_BODY_BYTES));
    } catch (com.fasterxml.jackson.core.JsonProcessingException e) {
      json(exchange, 400, JSON.createObjectNode().put("error", "invalid JSON body"));
      return;
    }
    List<String> paths = new java.util.ArrayList<>();
    if (body != null) {
      body.path("paths").forEach(p -> {
        if (p.isTextual() && !p.asText().isBlank()) {
          paths.add(p.asText());
        }
      });
    }
    if (paths.isEmpty()) {
      json(exchange, 400, JSON.createObjectNode().put("error", "paths must contain at least one file or directory"));
      return;
    }
    ImportResult result;
    synchronized (this) {
      result = importHandler.importPaths(paths);
    }
    ObjectNode answer = JSON.createObjectNode();
    answer.put("imported", result.imported());
    answer.put("skipped", result.skipped());
    answer.put("failed", result.failed());
    answer.set("errors", JSON.valueToTree(result.errors()));
    if (result.imported() > 0) {
      emitEvent("session_updated", answer);
    }
    json(exchange, 200, answer);
  }

  /** Atomically validates and saves {@code <home>/config.json} (0600). */
  private void putConfig(HttpExchange exchange, boolean bearerAuth) throws IOException {
    if (!mutationAllowed(exchange, bearerAuth)) {
      json(exchange, 403, JSON.createObjectNode().put("error", "not an authorized mutation request"));
      return;
    }
    if (home == null) {
      json(exchange, 409, JSON.createObjectNode().put("error", "this server was started without a home"));
      return;
    }
    JsonNode body;
    try {
      body = JSON.readTree(exchange.getRequestBody().readNBytes(MAX_BODY_BYTES));
    } catch (com.fasterxml.jackson.core.JsonProcessingException e) {
      json(exchange, 400, JSON.createObjectNode().put("error", "invalid JSON body"));
      return;
    }
    if (body == null || !body.isObject()) {
      json(exchange, 400, JSON.createObjectNode().put("error", "config must be a JSON object"));
      return;
    }
    ObjectNode clean = JSON.createObjectNode();
    clean.put("recordThinking", body.path("recordThinking").asBoolean(true));
    clean.put("redact", body.path("redact").asBoolean(true));
    if (body.has("exclude") && body.path("exclude").isArray()) {
      ArrayNode ex = clean.putArray("exclude");
      body.path("exclude").forEach(n -> {
        if (n.isTextual() && !n.asText().isBlank()) {
          ex.add(n.asText().strip());
        }
      });
    }
    if (body.has("localMcpServers") && body.path("localMcpServers").isArray()) {
      ArrayNode local = clean.putArray("localMcpServers");
      body.path("localMcpServers").forEach(n -> {
        if (n.isTextual() && !n.asText().isBlank()) {
          local.add(n.asText().strip());
        }
      });
    }
    byte[] formatted = (JSON.writerWithDefaultPrettyPrinter().writeValueAsString(clean) + "\n").getBytes(StandardCharsets.UTF_8);
    SummaryCache.writeOwnerOnlyAtomic(home.resolve("config.json"), formatted);
    networkUses.clear();
    emitEvent("config_updated", clean);
    json(exchange, 200, clean);
  }

  /** Runs SQLite VACUUM under {@link IngestLock} to reclaim freed space after deletions. */
  private void vacuum(HttpExchange exchange, boolean bearerAuth) throws IOException {
    if (!mutationAllowed(exchange, bearerAuth)) {
      json(exchange, 403, JSON.createObjectNode().put("error", "not an authorized mutation request"));
      return;
    }
    if (home == null || config == null || !Files.isRegularFile(config)) {
      json(exchange, 409, JSON.createObjectNode().put("error", "database configuration unavailable"));
      return;
    }
    java.util.Properties properties = new java.util.Properties();
    try (InputStream in = Files.newInputStream(config)) {
      properties.load(in);
    }
    String url = properties.getProperty("scalar.db.contact_points", "");
    if (!url.startsWith("jdbc:sqlite:")) {
      json(exchange, 400, JSON.createObjectNode().put("error", "VACUUM is only supported for SQLite"));
      return;
    }
    String dbPathStr = url.substring("jdbc:sqlite:".length());
    int q = dbPathStr.indexOf('?');
    if (q >= 0) {
      dbPathStr = dbPathStr.substring(0, q);
    }
    Path dbPath = Path.of(dbPathStr);
    long before = Files.isRegularFile(dbPath) ? Files.size(dbPath) : 0;
    synchronized (this) {
      try (java.nio.channels.FileChannel channel = IngestLock.open(home);
          java.nio.channels.FileLock lock = IngestLock.acquire(channel, LOCK_WAIT_MILLIS)) {
        if (lock == null) {
          json(exchange, 409, JSON.createObjectNode().put("error", "another ccrec process is writing; try again"));
          return;
        }
        try (java.sql.Connection conn = java.sql.DriverManager.getConnection(url);
            java.sql.Statement st = conn.createStatement()) {
          st.execute("VACUUM");
        } catch (java.sql.SQLException e) {
          json(exchange, 500, JSON.createObjectNode().put("error", "VACUUM failed: " + e.getMessage()));
          return;
        }
      }
    }
    long after = Files.isRegularFile(dbPath) ? Files.size(dbPath) : 0;
    ObjectNode answer = JSON.createObjectNode();
    answer.put("beforeBytes", before);
    answer.put("afterBytes", after);
    answer.put("reclaimedBytes", Math.max(0, before - after));
    json(exchange, 200, answer);
  }

  /** Runs read-only prompt-coach quantitative analysis for the native macOS app. */
  /** What the recordings say about how Claude Code should be set up. It changes nothing. */
  private void optimizeAnalyze(HttpExchange exchange, boolean bearerAuth) throws IOException {
    if (!mutationAllowed(exchange, bearerAuth)) {
      json(exchange, 403, JSON.createObjectNode().put("error", "not an authorized request"));
      return;
    }
    JsonNode body;
    byte[] raw = exchange.getRequestBody().readNBytes(MAX_BODY_BYTES);
    try {
      body = raw.length == 0 ? JSON.createObjectNode() : JSON.readTree(raw);
    } catch (com.fasterxml.jackson.core.JsonProcessingException e) {
      json(exchange, 400, JSON.createObjectNode().put("error", "invalid JSON body"));
      return;
    }
    String accountId = body.path("accountId").asText("").isBlank() ? currentAccountId : body.path("accountId").asText();
    if (accountId == null) {
      json(exchange, 400, JSON.createObjectNode().put("error", "accountId is required"));
      return;
    }
    SetupOptimizer.Request request =
        new SetupOptimizer.Request(
            body.path("target").asText("all"),
            body.path("sessionId").asText(null),
            body.path("project").asText(null),
            accountId,
            body.hasNonNull("days") ? body.path("days").asInt() : null,
            body.path("since").asText(null),
            body.path("until").asText(null),
            body.path("category").asText("all"),
            body.path("limit").asInt(30),
            notInstalledReason(accountId) == null,
            body.path("about").asText(null));
    ObjectNode analysis;
    try {
      analysis = oneAtATime(() -> SetupOptimizer.analyze(store, home, places, request, UiServer::inTimeOrder));
    } catch (IllegalArgumentException e) {
      json(exchange, 400, JSON.createObjectNode().put("error", e.getMessage()));
      return;
    }
    json(exchange, 200, analysis);
  }

  private void coachAnalyze(HttpExchange exchange, boolean bearerAuth) throws IOException {
    if (!mutationAllowed(exchange, bearerAuth)) {
      json(exchange, 403, JSON.createObjectNode().put("error", "not an authorized request"));
      return;
    }
    JsonNode body;
    byte[] raw = exchange.getRequestBody().readNBytes(MAX_BODY_BYTES);
    try {
      body = raw.length == 0 ? JSON.createObjectNode() : JSON.readTree(raw);
    } catch (com.fasterxml.jackson.core.JsonProcessingException e) {
      json(exchange, 400, JSON.createObjectNode().put("error", "invalid JSON body"));
      return;
    }
    String targetKind = body.path("targetKind").asText("all");
    String sessionId = body.path("sessionId").isTextual() ? body.path("sessionId").asText() : null;
    String accountId =
        body.path("accountId").isTextual() && !body.path("accountId").asText().isBlank()
            ? body.path("accountId").asText()
            : currentAccountId;
    Integer days = body.hasNonNull("days") ? body.path("days").asInt() : null;
    String since = body.path("since").isTextual() ? body.path("since").asText() : null;
    int limit = body.path("limit").asInt(50);

    PromptCoachAnalyzer.Request req =
        new PromptCoachAnalyzer.Request(targetKind, sessionId, accountId, days, since, limit);
    ObjectNode analysis = PromptCoachAnalyzer.analyze(store, home, req, UiServer::inTimeOrder);
    json(exchange, 200, analysis);
  }

  /** Keeps an SSE stream open for live updates until the client disconnects or the server closes. */
  private void events(HttpExchange exchange) throws IOException {
    exchange.getResponseHeaders().set("Content-Type", "text/event-stream; charset=utf-8");
    exchange.getResponseHeaders().set("Cache-Control", "no-cache");
    exchange.getResponseHeaders().set("Connection", "keep-alive");
    exchange.sendResponseHeaders(200, 0);
    OutputStream out = exchange.getResponseBody();
    eventSubscribers.add(out);
    try {
      synchronized (out) {
        out.write(": connected\n\n".getBytes(StandardCharsets.UTF_8));
        out.flush();
      }
      while (!closed && eventSubscribers.contains(out)) {
        try {
          Thread.sleep(15_000);
        } catch (InterruptedException e) {
          Thread.currentThread().interrupt();
          break;
        }
        if (closed) {
          break;
        }
        synchronized (out) {
          out.write(": ping\n\n".getBytes(StandardCharsets.UTF_8));
          out.flush();
        }
      }
    } catch (IOException ignored) {
      // Client disconnected.
    } finally {
      eventSubscribers.remove(out);
    }
  }

  // ---- the API --------------------------------------------------------------------------------

  private void api(HttpExchange exchange, String path, Map<String, String> query) throws IOException {
    String[] parts = Arrays.stream(path.split("/")).map(UiServer::decode).toArray(String[]::new);
    if (path.equals("health")) {
      json(exchange, 200, health());
    } else if (path.equals("config")) {
      json(exchange, 200, readConfig());
    } else if (path.equals("network/summary")) {
      json(exchange, 200, networkSummary(query.getOrDefault("account", currentAccountId), number(query, "days", 30, 3650)));
    } else if (path.equals("usage/by-skill")) {
      boolean includeInferred = !"0".equals(query.get("inferred"));
      json(
          exchange,
          200,
          oneAtATime(
              () ->
                  SkillUsage.aggregate(
                      store,
                      query.getOrDefault("account", currentAccountId),
                      number(query, "days", 30, 3650),
                      includeInferred,
                      MAX_SESSIONS,
                      UiServer::inTimeOrder)));
    } else if (path.equals("extensions")) {
      json(exchange, 200, extensions(query.getOrDefault("account", currentAccountId)));
    } else if (path.equals("extensions/usage")) {
      json(
          exchange,
          200,
          extensionUsage(query.getOrDefault("account", currentAccountId), number(query, "days", 30, 3650)));
    } else if (path.equals("extensions/detail")) {
      Optional<ObjectNode> detail =
          notInstalledReason(query.getOrDefault("account", currentAccountId)) == null
              ? extensionReport.detail(query.getOrDefault("id", ""), this::workingFolders)
              : Optional.empty();
      if (detail.isPresent()) {
        json(exchange, 200, detail.get());
      } else {
        text(exchange, 404, "no such extension; it may have been removed since the list was made");
      }
    } else if (path.equals("accounts")) {
      json(exchange, 200, accounts());
    } else if (path.equals("status")) {
      json(exchange, 200, status());
    } else if (path.equals("sessions")) {
      json(exchange, 200, sessions(query.getOrDefault("account", currentAccountId), number(query, "limit", 200, MAX_SESSIONS)));
    } else if (parts.length == 2 && parts[0].equals("sessions")) {
      Optional<ObjectNode> summary = summary(parts[1]);
      if (summary.isPresent()) {
        json(exchange, 200, summary.get());
      } else {
        json(exchange, 404, JSON.createObjectNode().put("error", "not recorded"));
      }
    } else if (parts.length == 3 && parts[0].equals("sessions") && parts[2].equals("records")) {
      json(exchange, 200, records(parts[1], query));
    } else if (parts.length == 3 && parts[0].equals("sessions") && parts[2].equals("network")) {
      json(exchange, 200, network(parts[1]));
    } else if (parts.length == 3 && parts[0].equals("sessions") && parts[2].equals("export.md")) {
      export(exchange, parts[1], query);
    } else if (parts.length == 2 && parts[0].equals("content") && parts[1].matches("[0-9a-f]{64}")) {
      Optional<String> content = store.content(parts[1]);
      if (content.isPresent()) {
        json(exchange, 200, JSON.createObjectNode().put("text", content.get()));
      } else {
        json(exchange, 404, JSON.createObjectNode().put("error", "no such content"));
      }
    } else {
      json(exchange, 404, JSON.createObjectNode().put("error", "no such resource"));
    }
  }

  private static int number(Map<String, String> query, String name, int otherwise, int most) {
    try {
      return Math.max(0, Math.min(most, Integer.parseInt(query.getOrDefault(name, String.valueOf(otherwise)))));
    } catch (NumberFormatException e) {
      return otherwise;
    }
  }

  private ObjectNode readConfig() throws IOException {
    ObjectNode node = JSON.createObjectNode();
    node.put("recordThinking", true);
    node.put("redact", true);
    node.putArray("exclude");
    node.putArray("localMcpServers");
    if (home != null && Files.isRegularFile(home.resolve("config.json"))) {
      try {
        JsonNode parsed = JSON.readTree(Files.readString(home.resolve("config.json")));
        if (parsed != null && parsed.isObject()) {
          node.put("recordThinking", parsed.path("recordThinking").asBoolean(true));
          node.put("redact", parsed.path("redact").asBoolean(true));
          if (parsed.path("exclude").isArray()) {
            node.set("exclude", parsed.path("exclude"));
          }
          if (parsed.path("localMcpServers").isArray()) {
            node.set("localMcpServers", parsed.path("localMcpServers"));
          }
        }
      } catch (com.fasterxml.jackson.core.JsonProcessingException ignored) {
        // Return defaults when unreadable.
      }
    }
    return node;
  }

  /** Cross-session outbound destination audit across recent sessions for one account. */
  private ObjectNode networkSummary(String accountId, int days) {
    ObjectNode node = JSON.createObjectNode();
    node.put("calls", 0);
    node.put("sessionsScanned", 0);
    ObjectNode categoriesNode = node.putObject("categories");
    ArrayNode hostsArray = node.putArray("hosts");
    if (accountId == null || accountId.isBlank()) {
      return node;
    }
    long cutoffMs = days <= 0 ? 0L : System.currentTimeMillis() - (long) days * 86_400_000L;
    Set<String> localMcp = localMcpServers();
    Map<String, ObjectNode> hosts = new java.util.LinkedHashMap<>();
    Map<String, Set<String>> hostSessions = new HashMap<>();
    Map<String, Integer> categories = new java.util.TreeMap<>();
    int totalCalls = 0;
    int scanned = 0;

    for (SessionRecord session : store.sessions(accountId, MAX_SESSIONS)) {
      long lastActivity = session.endedAt() != null ? session.endedAt() : session.startedAt();
      if (cutoffMs > 0 && lastActivity < cutoffMs) {
        continue;
      }
      scanned++;
      List<MessageRecord> all = store.messages(session.sessionId());
      Map<String, long[]> came = new HashMap<>();
      for (MessageRecord m : all) {
        if (m.kind().equals("tool_result") && m.toolUseId() != null) {
          came.put(m.toolUseId(), new long[] {m.contentBytes(), "error".equals(m.subtype()) ? 1 : 0});
        }
      }
      for (MessageRecord m : all) {
        if (!m.kind().equals("tool_use")) {
          continue;
        }
        Optional<NetworkUse.Use> use = networkUse(m, localMcp);
        if (use.isEmpty()) {
          continue;
        }
        totalCalls++;
        categories.merge(use.get().category(), 1, Integer::sum);
        long[] back = came.getOrDefault(m.toolUseId(), new long[2]);
        for (String host : use.get().hosts()) {
          ObjectNode row =
              hosts.computeIfAbsent(host, h -> JSON.createObjectNode().put("host", h).put("category", use.get().category()));
          row.put("calls", row.path("calls").asLong() + 1);
          row.put("sentBytes", row.path("sentBytes").asLong() + m.contentBytes());
          row.put("receivedBytes", row.path("receivedBytes").asLong() + back[0]);
          row.put("errors", row.path("errors").asLong() + back[1]);
          if (m.ts() != null) {
            row.put("lastAt", Math.max(row.path("lastAt").asLong(), m.ts()));
          }
          hostSessions.computeIfAbsent(host, h -> new java.util.LinkedHashSet<>()).add(session.sessionId());
        }
      }
    }
    node.put("calls", totalCalls);
    node.put("sessionsScanned", scanned);
    categories.forEach(categoriesNode::put);
    List<ObjectNode> rows = new java.util.ArrayList<>(hosts.values());
    for (ObjectNode row : rows) {
      Set<String> sids = hostSessions.getOrDefault(row.path("host").asText(), Set.of());
      row.put("sessionCount", sids.size());
      ArrayNode sidArr = row.putArray("sessionIds");
      sids.stream().limit(20).forEach(sidArr::add);
    }
    rows.sort(java.util.Comparator.comparingLong((ObjectNode r) -> r.path("calls").asLong()).reversed());
    hostsArray.addAll(rows);
    return node;
  }

  private ObjectNode health() {
    Runtime runtime = Runtime.getRuntime();
    ObjectNode node = JSON.createObjectNode();
    node.put("status", "ok");
    node.put("pid", ProcessHandle.current().pid());
    node.put("uptimeMs", Math.max(0, System.currentTimeMillis() - startedAtMs));
    node.put("heapUsedBytes", runtime.totalMemory() - runtime.freeMemory());
    node.put("heapMaxBytes", runtime.maxMemory());
    node.put("protocolVersion", 1);
    return node;
  }

  /** Reads every record of many sessions. Two such readings at once may not fit in the memory. */
  private <T> T oneAtATime(Supplier<T> reading) {
    wholeHistory.lock();
    try {
      return reading.get();
    } finally {
      wholeHistory.unlock();
    }
  }

  // ---- extensions of Claude Code ------------------------------------------------------------

  private ObjectNode extensions(String accountId) {
    String reason = notInstalledReason(accountId);
    ObjectNode node;
    if (reason == null) {
      node = extensionReport.list(workingFolders());
    } else {
      node = JSON.createObjectNode();
      node.put("unreadable", 0);
      node.putArray("items");
    }
    node.put("notInstalledReason", reason);
    return node;
  }

  private ObjectNode extensionUsage(String accountId, int days) throws IOException {
    String reason = notInstalledReason(accountId);
    Set<String> excluded = new java.util.HashSet<>();
    readConfig().path("exclude").forEach(entry -> excluded.add(entry.asText()));
    ObjectNode node =
        extensionReport.usage(
            oneAtATime(() -> ExtensionUsage.of(store, accountId, days, MAX_SESSIONS, UiServer::inTimeOrder)),
            reason == null ? workingFolders() : null,
            excluded);
    node.put("notInstalledReason", reason);
    node.put("days", days);
    // The queue and the marks of deletion are this Mac's, and say nothing of another account.
    boolean known = home != null && reason == null;
    node.put("waiting", known ? SpoolQueue.of(home.resolve("spool")).waiting() : 0);
    node.put("deleted", known ? SpoolQueue.deletedSince(home.resolve("spool"), days) : 0);
    return node;
  }

  /** Why nothing can be said of what is installed: the files here are those of the person using this Mac. */
  private String notInstalledReason(String accountId) {
    if (currentAccountId == null) {
      return "unknown_account";
    }
    return currentAccountId.equals(accountId) ? null : "other_account";
  }

  /** Where the sessions of the person using this Mac ran. */
  private List<Path> workingFolders() {
    if (currentAccountId == null) {
      return List.of();
    }
    return store.sessions(currentAccountId, Integer.MAX_VALUE).stream()
        .map(SessionRecord::projectPath)
        .filter(path -> path != null && !path.isBlank())
        .distinct()
        .map(Path::of)
        .toList();
  }

  private ObjectNode accounts() {
    ObjectNode node = JSON.createObjectNode();
    node.put("current", currentAccountId);
    ArrayNode accounts = node.putArray("accounts");
    for (Account account : store.accounts()) {
      accounts.add(JSON.valueToTree(account));
    }
    return node;
  }

  /** An account's sessions, newest first, each with what it spent in all. */
  private ArrayNode sessions(String accountId, int limit) {
    ArrayNode sessions = JSON.createArrayNode();
    if (accountId == null) {
      return sessions;
    }
    for (SessionRecord session : store.sessions(accountId, limit)) {
      ObjectNode node = JSON.valueToTree(session);
      long[] spent = new long[UsageRecord.COUNTERS];
      Set<String> models = new TreeSet<>();
      List<UsageRecord> byModel = store.usage(session.sessionId());
      ArrayNode usageByModel = JSON.createArrayNode();
      double estimated = 0;
      boolean priced = false;
      for (UsageRecord usage : byModel) {
        ObjectNode row = JSON.valueToTree(usage);
        java.util.OptionalDouble cost = dev.ccrec.model.Pricing.cost(usage);
        if (cost.isPresent()) {
          row.put("estCostUsd", cost.getAsDouble());
          estimated += cost.getAsDouble();
          priced = true;
        } else {
          row.putNull("estCostUsd");
        }
        usageByModel.add(row);
      }
      node.set("usageByModel", usageByModel);
      if (priced) {
        node.put("estCostUsd", estimated);
      } else {
        node.putNull("estCostUsd");
      }
      for (UsageRecord usage : byModel) {
        long[] counters = usage.counters();
        for (int i = 0; i < spent.length; i++) {
          spent[i] += counters[i];
        }
        if (usage.messages() > 0 && usage.outputTokens() > 0) {
          models.add(usage.model());
        }
      }
      node.set("usage", JSON.valueToTree(UsageRecord.of(null, null, null, spent)));
      node.set("models", JSON.valueToTree(models));
      sessions.add(node);
    }
    return sessions;
  }

  /** What `ccrec doctor` checks, and what the hooks and the ingests have been doing. */
  private ObjectNode status() throws IOException {
    ObjectNode status = JSON.createObjectNode();
    status.set("launcher", launcher);
    status.put("java", System.getProperty("java.version"));
    status.put("accounts", store.accounts().size());
    if (config != null && Files.isRegularFile(config)) {
      java.util.Properties properties = new java.util.Properties();
      try (InputStream in = Files.newInputStream(config)) {
        properties.load(in);
      }
      ObjectNode database = status.putObject("database");
      database.put("config", config.toString());
      database.put("storage", properties.getProperty("scalar.db.storage"));
      // Where it records, without what it takes to get in: a JDBC URL can carry a password.
      database.put(
          "contactPoints",
          String.valueOf(properties.getProperty("scalar.db.contact_points")).replaceAll("(?i)(password=)[^&;]*", "$1…").replaceAll("://[^/@]*@", "://…@"));
    }
    if (home != null) {
      status.put("home", home.toString());
      status.set("queue", JSON.valueToTree(SpoolQueue.of(home.resolve("spool"))));
      Path settings = home.resolve("config.json");
      if (Files.isRegularFile(settings)) {
        try {
          status.set("settings", JSON.readTree(Files.readString(settings)));
        } catch (com.fasterxml.jackson.core.JsonProcessingException e) {
          status.put("settingsError", String.valueOf(e.getOriginalMessage()));
        }
      }
      Path log = home.resolve("logs").resolve("ingest.log");
      if (Files.isRegularFile(log)) {
        List<String> lines = Files.readAllLines(log, StandardCharsets.UTF_8);
        status.set("ingestLog", JSON.valueToTree(lines.subList(Math.max(0, lines.size() - LOG_LINES), lines.size())));
      }
    }
    return status;
  }

  private Optional<ObjectNode> summary(String sessionId) {
    Optional<SessionRecord> session = store.session(sessionId, currentAccountId);
    List<MessageRecord> messages = store.messages(sessionId);
    if (session.isEmpty() && messages.isEmpty()) {
      return Optional.empty();
    }
    ObjectNode summary = SessionSummary.of(sessionId, session, messages, store.usage(sessionId));
    Set<String> agents = new TreeSet<>();
    Map<String, Integer> kinds = new java.util.TreeMap<>();
    for (MessageRecord m : messages) {
      agents.add(m.agentId());
      kinds.merge(m.kind(), 1, Integer::sum);
    }
    // What the conversation view can filter by.
    summary.set("agents", JSON.valueToTree(agents));
    summary.set("kinds", JSON.valueToTree(kinds));
    return Optional.of(summary);
  }

  /**
   * A page of a session's records in the order they happened — or, with {@code order=desc}, from the
   * latest back — optionally of some kinds and one agent only. The
   * text is its beginning; {@code whole} says whether that is all of it.
   */
  private ObjectNode records(String sessionId, Map<String, String> query) {
    Set<String> kinds = query.containsKey("kinds") ? Set.of(query.get("kinds").split(",")) : null;
    String agent = query.get("agent");
    int offset = number(query, "offset", 0, Integer.MAX_VALUE);
    int limit = number(query, "limit", PAGE_RECORDS, PAGE_RECORDS);
    List<MessageRecord> matching = new java.util.ArrayList<>();
    List<MessageRecord> all = inTimeOrder(store.messages(sessionId));
    if ("1".equals(query.get("network"))) {
      // Only the calls that reach beyond this machine and Claude, each with what came back.
      String host = query.get("host");
      Set<String> categories = query.containsKey("categories") ? Set.of(query.get("categories").split(",")) : null;
      Set<String> localMcp = localMcpServers();
      Set<MessageRecord> reaching = java.util.Collections.newSetFromMap(new java.util.IdentityHashMap<>());
      Set<String> calls = new java.util.HashSet<>();
      for (MessageRecord m : all) {
        if (m.kind().equals("tool_use") && (agent == null || agent.equals(m.agentId()))) {
          Optional<NetworkUse.Use> use = networkUse(m, localMcp);
          if (use.isPresent()
              && (host == null || use.get().hosts().contains(host))
              && (categories == null || categories.contains(use.get().category()))) {
            reaching.add(m);
            if (m.toolUseId() != null) {
              calls.add(m.toolUseId());
            }
          }
        }
      }
      for (MessageRecord m : all) {
        if (reaching.contains(m)
            || (m.kind().equals("tool_result") || m.kind().equals("mcp_meta")) && calls.contains(m.toolUseId())) {
          matching.add(m);
        }
      }
    } else {
      for (MessageRecord m : all) {
        if ((kinds == null || kinds.contains(m.kind())) && (agent == null || agent.equals(m.agentId()))) {
          matching.add(m);
        }
      }
    }
    // Newest first when asked: the end of a long session is then on the first page.
    if ("desc".equals(query.get("order"))) {
      java.util.Collections.reverse(matching);
    }
    ObjectNode page = JSON.createObjectNode();
    ArrayNode records = page.putArray("records");
    Set<String> localMcpServers = localMcpServers();
    for (MessageRecord m : matching.subList(Math.min(offset, matching.size()), (int) Math.min((long) offset + limit, matching.size()))) {
      ObjectNode node = records.addObject();
      node.put("agentId", m.agentId());
      node.put("lineNo", m.lineNo());
      node.put("blockNo", m.blockNo());
      node.put("kind", m.kind());
      node.put("subtype", m.subtype());
      node.put("ts", m.ts());
      node.put("model", m.model());
      node.put("toolName", m.toolName());
      node.put("toolUseId", m.toolUseId());
      node.put("contentHash", m.contentHash());
      node.put("contentBytes", m.contentBytes());
      String preview = m.preview() == null ? "" : m.preview();
      boolean whole = preview.length() <= LISTED_CHARS && m.contentBytes() <= preview.getBytes(StandardCharsets.UTF_8).length;
      node.put("text", preview.length() <= LISTED_CHARS ? preview : preview.substring(0, cut(preview)));
      node.put("whole", whole);
      node.put("inputTokens", m.inputTokens());
      node.put("outputTokens", m.outputTokens());
      node.put("cacheReadTokens", m.cacheReadTokens());
      node.put("cacheCreationTokens", m.cacheCreationTokens());
      JsonNode attributes = SessionSummary.attributes(m);
      if (!attributes.isEmpty()) {
        node.set("attributes", attributes);
      }
      if (m.kind().equals("tool_use")) {
        networkUse(m, localMcpServers).ifPresent(use -> node.set("network", JSON.valueToTree(use)));
      }
    }
    page.put("offset", offset);
    page.put("total", matching.size());
    return page;
  }

  /**
   * A session's records in the order they happened, a sub-agent's among the main thread's where it
   * ran. The store gives the main thread first and each sub-agent after it, which read backwards
   * put a sub-agent's hours-old records at the top as if they were the latest.
   *
   * <p>A record without a time of its own takes the time of what precedes it in its transcript (or,
   * at the very start, of what follows), and within one transcript the order of the lines is kept
   * whatever their times say.
   */
  public static List<MessageRecord> inTimeOrder(List<MessageRecord> records) {
    Map<String, Long> first = new HashMap<>();
    for (MessageRecord m : records) {
      if (m.ts() != null) {
        first.putIfAbsent(m.agentId(), m.ts());
      }
    }
    Map<String, Long> latest = new HashMap<>();
    long[] at = new long[records.size()];
    Integer[] order = new Integer[records.size()];
    for (int i = 0; i < records.size(); i++) {
      MessageRecord m = records.get(i);
      long before = latest.getOrDefault(m.agentId(), first.getOrDefault(m.agentId(), 0L));
      at[i] = m.ts() == null ? before : Math.max(before, m.ts());
      latest.put(m.agentId(), at[i]);
      order[i] = i;
    }
    // Stable, and the store's order breaks a tie: the main thread before a sub-agent.
    java.util.Arrays.sort(order, java.util.Comparator.comparingLong(i -> at[i]));
    List<MessageRecord> sorted = new java.util.ArrayList<>(records.size());
    for (int i : order) {
      sorted.add(records.get(i));
    }
    return sorted;
  }

  // ---- what reaches beyond this machine ----------------------------------------------------

  /**
   * Whether a tool call reaches beyond this machine and Claude, and where to. A shell command or an
   * MCP input longer than what the record keeps at hand is read in full, once, and remembered.
   */
  private Optional<NetworkUse.Use> networkUse(MessageRecord m, Set<String> localMcpServers) {
    if (m.toolName() == null || m.contentHash() == null) {
      return Optional.empty();
    }
    String key = m.toolName() + "\n" + m.contentHash() + "\n" + localMcpServers.hashCode();
    Optional<NetworkUse.Use> known = networkUses.get(key);
    if (known != null) {
      return known;
    }
    String input = m.preview() == null ? "" : m.preview();
    boolean cutShort = m.contentBytes() > input.getBytes(StandardCharsets.UTF_8).length;
    if (cutShort && (m.toolName().equals("Bash") || m.toolName().startsWith("mcp__"))) {
      input = store.content(m.contentHash()).orElse(input);
    }
    Optional<NetworkUse.Use> use = NetworkUse.of(m.toolName(), input, localMcpServers);
    if (networkUses.size() > 50_000) {
      networkUses.clear();
    }
    networkUses.put(key, use);
    return use;
  }

  /** The MCP servers the settings say stay on this machine. */
  private Set<String> localMcpServers() {
    Set<String> servers = new java.util.HashSet<>();
    if (home != null && Files.isRegularFile(home.resolve("config.json"))) {
      try {
        JSON.readTree(Files.readString(home.resolve("config.json"))).path("localMcpServers").forEach(s -> servers.add(s.asText()));
      } catch (IOException e) {
        // Settings that cannot be read name no server.
      }
    }
    return servers;
  }

  /** Where a session's tool calls went, by destination: how often, how much was sent and came back. */
  private ObjectNode network(String sessionId) {
    Set<String> localMcp = localMcpServers();
    List<MessageRecord> all = store.messages(sessionId);
    Map<String, long[]> came = new HashMap<>();
    for (MessageRecord m : all) {
      if (m.kind().equals("tool_result") && m.toolUseId() != null) {
        came.put(m.toolUseId(), new long[] {m.contentBytes(), "error".equals(m.subtype()) ? 1 : 0});
      }
    }
    Map<String, ObjectNode> hosts = new java.util.LinkedHashMap<>();
    Map<String, Integer> categories = new java.util.TreeMap<>();
    int calls = 0;
    for (MessageRecord m : all) {
      if (!m.kind().equals("tool_use")) {
        continue;
      }
      Optional<NetworkUse.Use> use = networkUse(m, localMcp);
      if (use.isEmpty()) {
        continue;
      }
      calls++;
      categories.merge(use.get().category(), 1, Integer::sum);
      long[] back = came.getOrDefault(m.toolUseId(), new long[2]);
      for (String host : use.get().hosts()) {
        ObjectNode row = hosts.computeIfAbsent(host, h -> JSON.createObjectNode().put("host", h).put("category", use.get().category()));
        row.put("calls", row.path("calls").asLong() + 1);
        row.put("sentBytes", row.path("sentBytes").asLong() + m.contentBytes());
        row.put("receivedBytes", row.path("receivedBytes").asLong() + back[0]);
        row.put("errors", row.path("errors").asLong() + back[1]);
        if (m.ts() != null) {
          row.put("lastAt", Math.max(row.path("lastAt").asLong(), m.ts()));
        }
      }
    }
    ObjectNode node = JSON.createObjectNode();
    node.put("calls", calls);
    node.set("categories", JSON.valueToTree(categories));
    List<ObjectNode> rows = new java.util.ArrayList<>(hosts.values());
    rows.sort(java.util.Comparator.comparingLong((ObjectNode row) -> row.path("calls").asLong()).reversed());
    node.putArray("hosts").addAll(rows);
    return node;
  }

  /** A session's conversation as a Markdown file to save, as {@code ccrec export} writes it. */
  private void export(HttpExchange exchange, String sessionId, Map<String, String> query) throws IOException {
    Optional<SessionRecord> session = store.session(sessionId, currentAccountId);
    List<MessageRecord> messages = store.messages(sessionId);
    if (session.isEmpty() && messages.isEmpty()) {
      json(exchange, 404, JSON.createObjectNode().put("error", "not recorded"));
      return;
    }
    SessionMarkdown.Options options =
        new SessionMarkdown.Options(
            !"0".equals(query.get("thinking")),
            !"0".equals(query.get("tools")),
            SessionMarkdown.Options.DEFAULT_MAX_TOOL_CHARS,
            "ja".equals(query.get("lang")) ? "ja" : "en",
            java.time.ZoneId.systemDefault());
    String markdown = SessionMarkdown.of(sessionId, session, messages, store::content, options);
    String name = SessionMarkdown.fileName(sessionId, session, options.zone());
    // The plain name for browsers that read no other; the whole one, in any script, for those that do.
    String plain = name.replaceAll("[^A-Za-z0-9._-]", "_");
    String encoded = java.net.URLEncoder.encode(name, StandardCharsets.UTF_8).replace("+", "%20");
    exchange
        .getResponseHeaders()
        .set("Content-Disposition", "attachment; filename=\"" + plain + "\"; filename*=UTF-8''" + encoded);
    send(exchange, 200, "text/markdown; charset=utf-8", markdown.getBytes(StandardCharsets.UTF_8));
  }

  private static int cut(String text) {
    return Character.isHighSurrogate(text.charAt(LISTED_CHARS - 1)) ? LISTED_CHARS - 1 : LISTED_CHARS;
  }

  // ---- answering ------------------------------------------------------------------------------

  private static void resource(HttpExchange exchange, String name) throws IOException {
    try (InputStream in = UiServer.class.getResourceAsStream("/ui/" + name)) {
      if (in == null) {
        text(exchange, 404, "not found");
        return;
      }
      send(exchange, 200, CONTENT_TYPES.get(name.substring(name.lastIndexOf('.') + 1)), in.readAllBytes());
    }
  }

  private static void json(HttpExchange exchange, int status, JsonNode body) throws IOException {
    send(exchange, status, "application/json; charset=utf-8", JSON.writeValueAsBytes(body));
  }

  private static void text(HttpExchange exchange, int status, String body) throws IOException {
    send(exchange, status, "text/plain; charset=utf-8", body.getBytes(StandardCharsets.UTF_8));
  }

  private static void send(HttpExchange exchange, int status, String contentType, byte[] body) throws IOException {
    exchange.getResponseHeaders().set("Content-Type", contentType);
    exchange.sendResponseHeaders(status, body.length == 0 ? -1 : body.length);
    if (body.length > 0) {
      try (OutputStream out = exchange.getResponseBody()) {
        out.write(body);
      }
    }
  }
}
