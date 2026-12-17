package dev.ccrec.cli;

import com.fasterxml.jackson.core.JsonProcessingException;
import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ArrayNode;
import com.fasterxml.jackson.databind.node.ObjectNode;
import dev.ccrec.extensions.ExtensionReport;
import dev.ccrec.ingest.Ingester;
import dev.ccrec.ingest.Pauses;
import dev.ccrec.model.Account;
import dev.ccrec.model.MessageRecord;
import dev.ccrec.model.SessionRecord;
import dev.ccrec.model.UsageRecord;
import dev.ccrec.optimize.SetupOptimizer;
import dev.ccrec.redact.Redactor;
import dev.ccrec.store.RecordStore;
import dev.ccrec.store.ScalarDbRecordStore;
import dev.ccrec.sync.Syncer;
import dev.ccrec.ui.UiServer;
import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStream;
import java.io.PrintStream;
import java.nio.channels.FileChannel;
import java.nio.channels.FileLock;
import java.nio.charset.StandardCharsets;
import java.nio.file.DirectoryStream;
import java.nio.file.Files;
import java.nio.file.NoSuchFileException;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneId;
import java.time.format.DateTimeFormatter;
import java.time.format.DateTimeParseException;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Properties;
import java.util.Set;

/**
 * The engine's command line. The Node launcher ({@code ccrec}) resolves the home directory and the
 * identity, then delegates here; this class is not meant to be typed by hand.
 */
public final class Main {

  private static final ObjectMapper JSON = new ObjectMapper();
  private static final DateTimeFormatter TIME =
      DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm").withZone(ZoneId.systemDefault());
  private static final long LOCK_WAIT_MILLIS = 60_000;
  private static final Duration QUEUE_RETENTION = Duration.ofDays(30);
  private static final int DELETE_GROUP = 50;

  private final Path home;
  private final Path config;
  private final Map<String, String> options;
  private final List<String> positional;
  private final PrintStream out = new PrintStream(System.out, true, StandardCharsets.UTF_8);

  private Main(Path home, Path config, Map<String, String> options, List<String> positional) {
    this.home = home;
    this.config = config;
    this.options = options;
    this.positional = positional;
  }

  public static void main(String[] args) {
    try {
      System.exit(run(args));
    } catch (UsageException e) {
      System.err.println("ccrec: " + e.getMessage());
      System.exit(2);
    } catch (Exception e) {
      printError(null, e);
      System.exit(1);
    }
  }

  private static void printError(String what, Exception e) {
    System.err.println("ccrec: " + (what == null ? "" : what + ": ") + e);
    for (Throwable cause = e.getCause(); cause != null; cause = cause.getCause()) {
      System.err.println("  caused by: " + cause);
    }
  }

  static int run(String[] args) throws IOException {
    if (args.length == 0) {
      throw new UsageException("missing command");
    }
    Map<String, String> options = new HashMap<>();
    List<String> positional = new ArrayList<>();
    Set<String> flags = Set.of("json", "full", "dry-run", "no-thinking", "no-tools");
    for (int i = 1; i < args.length; i++) {
      String arg = args[i];
      if (!arg.startsWith("--")) {
        positional.add(arg);
        continue;
      }
      String name = arg.substring(2);
      int equals = name.indexOf('=');
      if (equals >= 0) {
        options.put(name.substring(0, equals), name.substring(equals + 1));
      } else if (flags.contains(name)) {
        options.put(name, "true");
      } else if (i + 1 < args.length) {
        options.put(name, args[++i]);
      } else {
        throw new UsageException("option --" + name + " needs a value");
      }
    }
    String homeOption = options.get("home");
    if (homeOption == null) {
      throw new UsageException("--home is required");
    }
    Path home = Path.of(homeOption);
    Path config = Path.of(options.getOrDefault("config", home.resolve("database.properties").toString()));
    Main main = new Main(home, config, options, positional);
    return switch (args[0]) {
      case "ingest" -> main.ingest();
      case "import" -> main.importTranscripts();
      case "sessions" -> main.sessions();
      case "show" -> main.show();
      case "delete" -> main.delete();
      case "usage" -> main.usage();
      case "summary" -> main.summary();
      case "export" -> main.export();
      case "optimize" -> main.optimize();
      case "ui" -> main.ui();
      case "daemon" -> main.daemon();
      default -> throw new UsageException("unknown command: " + args[0]);
    };
  }

  // ---- write commands -------------------------------------------------------------------------

  private record IngestRun(int ingested, int failed, String lastAccountId) {}

  /**
   * Ingests what the hooks queued under {@code spool/}: every session, or with {@code --session} that
   * one and any other whose ingest was requested and has not succeeded since — so a run that was cut
   * short, timed out on the lock or could not start is made up for by the next one.
   */
  private int ingest() throws IOException {
    Path spool = home.resolve("spool");
    if (!Files.isDirectory(spool)) {
      return 0;
    }
    String only = options.get("session");
    try (FileChannel lockChannel = openLock();
        FileLock lock = acquire(lockChannel)) {
      if (lock == null) {
        // Another ingest holds the store; the session stays waiting and a later run takes it.
        return 0;
      }
      try (RecordStore store = openStoreForWriting()) {
        IngestRun result = ingestWithOpenStore(store, only);
        String cacheAccount = result.lastAccountId() != null ? result.lastAccountId() : currentAccountOrNull();
        SummaryCache.write(home, store, cacheAccount);
        return result.failed() == 0 ? 0 : 1;
      }
    }
  }

  private IngestRun ingestWithOpenStore(RecordStore store, String only) throws IOException {
    Path spool = home.resolve("spool");
    if (!Files.isDirectory(spool)) {
      return new IngestRun(0, 0, null);
    }
    int ingested = 0;
    int failed = 0;
    String lastAccountId = null;
    try (DirectoryStream<Path> entries = Files.newDirectoryStream(spool, "*.json")) {
      for (Path entry : entries) {
        // One entry that cannot be ingested must not keep the sessions after it from being recorded.
        try {
          String recordedAccount = ingestQueued(store, entry, only);
          if (recordedAccount != null) {
            ingested++;
            lastAccountId = recordedAccount;
          }
        } catch (JsonProcessingException | UsageException e) {
          // It will never read any better: set it aside rather than fail on it at every hook.
          failed++;
          printError(entry.getFileName() + " is malformed, set aside as .bad", e);
          Files.move(
              entry,
              entry.resolveSibling(entry.getFileName() + ".bad"),
              StandardCopyOption.REPLACE_EXISTING);
        } catch (IOException | RuntimeException e) {
          failed++;
          printError(entry.getFileName() + " stays queued", e);
        }
      }
    }
    return new IngestRun(ingested, failed, lastAccountId);
  }

  private String ingestQueued(RecordStore store, Path entry, String only) throws IOException {
    // Taken before the entry is read: an event the hook queues from here on is still waiting afterwards.
    Instant started = Instant.now();
    JsonNode queued = JSON.readTree(Files.readString(entry));
    String sessionId = queued.path("session_id").asText("");
    if (sessionId.isEmpty()) {
      throw new UsageException("the entry has no session_id");
    }
    Path done = SpoolQueue.done(entry);
    if (only != null && !only.equals(sessionId) && !SpoolQueue.waiting(queued, done)) {
      // Up to date. A session that never ended (a crash, a closed laptop) would otherwise stay forever.
      if (Files.getLastModifiedTime(entry).toInstant().isBefore(started.minus(QUEUE_RETENTION))) {
        Files.deleteIfExists(entry);
        Files.deleteIfExists(done);
      }
      return null;
    }
    Path transcript = Path.of(queued.path("transcript_path").asText(""));
    if (!Files.isRegularFile(transcript)) {
      if (queued.path("ended").asBoolean(false)) {
        // Opened and closed with nothing said: Claude Code writes no transcript for that, and now
        // never will. There is nothing to record, so it is not left waiting for one.
        out.printf("%s  ended without a transcript: nothing to record%n", sessionId);
        Files.deleteIfExists(entry);
        Files.deleteIfExists(done);
        return null;
      }
      if (!SpoolQueue.waiting(queued, done)) {
        // A session that has only started may have no transcript yet.
        return null;
      }
      if (Files.getLastModifiedTime(entry).toInstant().isBefore(started.minus(QUEUE_RETENTION))) {
        out.printf("%s  dropped from the queue: its transcript %s never appeared%n", sessionId, transcript);
        Files.deleteIfExists(entry);
        Files.deleteIfExists(done);
        return null;
      }
      // Asked for and not there: it stays waiting, where `ccrec doctor` shows it, rather than pass
      // for recorded.
      throw new NoSuchFileException(transcript.toString(), null, "the transcript to record is not there");
    }
    Account acc = account(queued.path("account"));
    Ingester ingester = ingester(store, queued.path("host_id").asText("unknown-host"));
    report(ingester.ingestSession(transcript, sessionId, acc));
    if (queued.path("ended").asBoolean(false)) {
      Files.deleteIfExists(entry);
      Files.deleteIfExists(done);
    } else {
      // The mark of success `ccrec doctor` and the next run compare the hook's requests against. The
      // time is written into it: a file system may keep modification times to the second only.
      Files.writeString(done, started.toString());
    }
    return acc.accountId();
  }

  /** Ingests transcript files or directories directly, under the caller's identity. */
  private int importTranscripts() throws IOException {
    if (positional.isEmpty()) {
      throw new UsageException("import needs at least one transcript file or directory");
    }
    JsonNode identity = identity();
    List<Path> transcripts = new ArrayList<>();
    for (String argument : positional) {
      Path path = Path.of(argument);
      if (Files.isDirectory(path)) {
        try (DirectoryStream<Path> files = Files.newDirectoryStream(path, "*.jsonl")) {
          files.forEach(transcripts::add);
        }
      } else if (Files.isRegularFile(path)) {
        transcripts.add(path);
      } else {
        throw new UsageException("no such transcript: " + argument);
      }
    }
    int failed = 0;
    try (FileChannel lockChannel = openLock();
        FileLock lock = acquire(lockChannel)) {
      if (lock == null) {
        throw new IllegalStateException("another ccrec process is writing; try again");
      }
      try (RecordStore store = openStoreForWriting()) {
        Ingester ingester = ingester(store, identity.path("host_id").asText("unknown-host"));
        Account account = account(identity.path("account"));
        for (Path transcript : transcripts) {
          try {
            if (optedOut(transcript)) {
              out.printf("%s  skipped: its project carries .ccrec-ignore%n", transcript.getFileName());
              continue;
            }
            String name = transcript.getFileName().toString();
            String sessionId = Account.keySafe(name.substring(0, name.length() - ".jsonl".length()));
            report(ingester.ingestSession(transcript, sessionId, account));
          } catch (IOException | RuntimeException e) {
            failed++;
            printError(transcript + " was not imported", e);
          }
        }
        SummaryCache.write(home, store, account.accountId());
      }
    }
    return failed == 0 ? 0 : 1;
  }

  /**
   * Whether the directory the session started in, or one above it, carries {@code .ccrec-ignore} —
   * the same opt-out the hook honours.
   */
  private static boolean optedOut(Path transcript) throws IOException {
    try (BufferedReader reader = Files.newBufferedReader(transcript, StandardCharsets.UTF_8)) {
      String raw;
      // The working directory is on the first conversation line; bookkeeping lines come before it.
      for (int read = 0; read < 200 && (raw = reader.readLine()) != null; read++) {
        JsonNode cwd;
        try {
          cwd = raw.isBlank() ? null : JSON.readTree(raw).path("cwd");
        } catch (JsonProcessingException e) {
          continue;
        }
        if (cwd == null || !cwd.isTextual()) {
          continue;
        }
        for (Path dir = Path.of(cwd.asText()); dir != null; dir = dir.getParent()) {
          if (Files.exists(dir.resolve(".ccrec-ignore"))) {
            return true;
          }
        }
        return false;
      }
    }
    return false;
  }

  /**
   * Deletes recorded sessions — those named, or with {@code --before} / {@code --older-than} those of
   * the account whose last activity is that old — and keeps the hooks from recording them again: a
   * session still open would otherwise be back, in part, at its next response.
   */
  private int delete() throws IOException {
    Instant cutoff = cutoff();
    if (positional.isEmpty() == (cutoff == null)) {
      throw new UsageException("delete needs session ids, or --before <date> or --older-than <days>d");
    }
    boolean dryRun = options.containsKey("dry-run");
    String accountId =
        options.containsKey("account") ? options.get("account") : account(identity().path("account")).accountId();
    // Where this machine's ingest positions are, for a session that has no row to say.
    String hostId = System.getenv("CCREC_IDENTITY_JSON") == null ? null : text(identity(), "host_id");
    int missing = 0;
    try (FileChannel lockChannel = openLock();
        FileLock lock = acquire(lockChannel)) {
      if (lock == null) {
        throw new IllegalStateException("another ccrec process is writing; try again");
      }
      try (RecordStore store = openStoreForWriting()) {
        List<String> sessionIds = new ArrayList<>(positional);
        if (cutoff != null) {
          for (SessionRecord s : store.sessions(accountId, Integer.MAX_VALUE)) {
            long lastActivity = s.endedAt() != null ? s.endedAt() : s.startedAt();
            if (lastActivity < cutoff.toEpochMilli()) {
              sessionIds.add(s.sessionId());
              if (dryRun) {
                out.printf(
                    "%s  %s  %s%n",
                    TIME.format(Instant.ofEpochMilli(lastActivity)),
                    s.sessionId(),
                    s.title() != null ? s.title() : s.projectPath() != null ? s.projectPath() : "");
              }
            }
          }
          out.printf(
              "%d session%s of %s last active before %s%s%n",
              sessionIds.size(),
              sessionIds.size() == 1 ? "" : "s",
              accountId,
              TIME.format(cutoff),
              dryRun ? "; nothing deleted" : "");
        }
        if (dryRun) {
          return 0;
        }
        long records = 0;
        long contents = 0;
        // In groups, so that what is known of the sessions being deleted stays small.
        for (int from = 0; from < sessionIds.size(); from += DELETE_GROUP) {
          List<String> group = sessionIds.subList(from, Math.min(from + DELETE_GROUP, sessionIds.size()));
          for (Map.Entry<String, RecordStore.Deleted> entry : store.deleteSessions(group, accountId, hostId).entrySet()) {
            String sessionId = entry.getKey();
            RecordStore.Deleted deleted = entry.getValue();
            if (!deleted.anything()) {
              missing++;
              out.printf("%s  not recorded%n", sessionId);
              continue;
            }
            // Named, it may be resumed some day; picked by its age, only if the hooks still hold it.
            SpoolQueue.forget(home.resolve("spool"), sessionId, cutoff == null);
            records += deleted.messages();
            contents += deleted.contents();
            out.printf(
                "%s  deleted  records=%d  contents=%d  contents kept for other sessions=%d%n",
                sessionId, deleted.messages(), deleted.contents(), deleted.sharedContents());
          }
        }
        if (cutoff != null) {
          int gone = sessionIds.size() - missing;
          out.printf("deleted %d session%s  records=%d  contents=%d%n", gone, gone == 1 ? "" : "s", records, contents);
        }
        SummaryCache.write(home, store, accountId);
      }
    }
    return missing == 0 ? 0 : 1;
  }

  /** The time --before (a date, or an instant) or --older-than (days) names; null when neither is given. */
  private Instant cutoff() {
    String before = options.get("before");
    String olderThan = options.get("older-than");
    if (before != null && olderThan != null) {
      throw new UsageException("give --before or --older-than, not both");
    }
    if (olderThan != null) {
      if (!olderThan.matches("\\d{1,5}d")) {
        throw new UsageException("--older-than needs a number of days such as 90d, not \"" + olderThan + "\"");
      }
      return Instant.now().minus(Duration.ofDays(Long.parseLong(olderThan.substring(0, olderThan.length() - 1))));
    }
    if (before == null) {
      return null;
    }
    try {
      return java.time.LocalDate.parse(before).atStartOfDay(ZoneId.systemDefault()).toInstant();
    } catch (DateTimeParseException notADate) {
      try {
        return Instant.parse(before);
      } catch (DateTimeParseException e) {
        throw new UsageException("--before needs a date such as 2026-07-01, not \"" + before + "\"");
      }
    }
  }

  private void report(Ingester.Summary summary) {
    out.printf(
        "%s  files=%d  new lines=%d  new records=%d%n",
        summary.sessionId(), summary.files(), summary.lines(), summary.messages());
  }

  private Ingester ingester(RecordStore store, String hostId) throws IOException {
    JsonNode settings = settings();
    Set<String> excluded = new java.util.HashSet<>();
    settings.path("exclude").forEach(entry -> excluded.add(entry.asText()));
    return new Ingester(
        store,
        settings.path("redact").asBoolean(true) ? Redactor.standard() : Redactor.NONE,
        Syncer.NONE,
        settings.path("recordThinking").asBoolean(true),
        hostId,
        excluded,
        new Pauses(home));
  }

  // ---- read commands --------------------------------------------------------------------------

  private int sessions() throws IOException {
    List<SessionRecord> sessions;
    try (RecordStore store = openStore()) {
      sessions = listed(store);
    }
    if (options.containsKey("json")) {
      ArrayNode array = JSON.createArrayNode();
      sessions.forEach(session -> array.add(JSON.valueToTree(session)));
      out.println(array.toPrettyString());
      return 0;
    }
    for (SessionRecord s : sessions) {
      out.printf(
          "%s  %s  %s  %s%s%n",
          TIME.format(Instant.ofEpochMilli(s.startedAt())),
          s.sessionId(),
          s.accountId(),
          s.model() != null ? s.model() + "  " : "",
          s.title() != null ? s.title() : s.projectPath() != null ? s.projectPath() : "");
    }
    return 0;
  }

  /** The sessions --day [--org], or else --account, selects: the caller's own by default. */
  private List<SessionRecord> listed(RecordStore store) throws IOException {
    int limit = number("limit", "30");
    if (options.containsKey("day")) {
      String org = options.containsKey("org") ? options.get("org") : account(identity().path("account")).orgId();
      return store.sessionsByDay(org, number("day", null), limit);
    }
    String accountId =
        options.containsKey("account") ? options.get("account") : account(identity().path("account")).accountId();
    return store.sessions(accountId, limit);
  }

  private int number(String option, String otherwise) {
    String value = options.getOrDefault(option, otherwise).replace("-", "");
    try {
      return Integer.parseInt(value);
    } catch (NumberFormatException e) {
      throw new UsageException("--" + option + " needs a number, not \"" + options.get(option) + "\"");
    }
  }

  /**
   * Tokens and API messages per model: of the sessions named, or else of the sessions {@code
   * sessions} would list with the same options — summed per account.
   */
  /**
   * What the recordings say about how Claude Code should be set up, as JSON: {@code optimize [all |
   * session:<id> | <project folder>]} with {@code --days}, {@code --since}, {@code --until}, {@code
   * --category}, {@code --limit} and {@code --account}.
   */
  private int optimize() throws IOException {
    String target = positional.isEmpty() ? "all" : positional.get(0);
    String session = target.startsWith("session:") ? target.substring("session:".length()) : null;
    String project = session == null && !target.equals("all") ? target : null;
    String own = currentAccountOrNull();
    String accountId = options.getOrDefault("account", own);
    if (accountId == null) {
      throw new UsageException("whose sessions? --account is required without an identity");
    }
    try (RecordStore store = openStore()) {
      ObjectNode analysis =
          SetupOptimizer.analyze(
              store,
              home,
              ExtensionReport.Places.ofThisMachine(),
              new SetupOptimizer.Request(
                  session != null ? "session" : project != null ? "project" : "all",
                  session,
                  project,
                  accountId,
                  options.containsKey("days") ? number("days", null) : null,
                  options.get("since"),
                  options.get("until"),
                  options.get("category"),
                  number("limit", "30"),
                  accountId.equals(own)),
              UiServer::inTimeOrder);
      out.println(JSON.writerWithDefaultPrettyPrinter().writeValueAsString(analysis));
      return 0;
    } catch (IllegalArgumentException e) {
      throw new UsageException(e.getMessage());
    }
  }

  private int usage() throws IOException {
    List<UsageRecord> rows = new ArrayList<>();
    int sessions;
    try (RecordStore store = openStore()) {
      if (!store.usageBuilt()) {
        // The sums of sessions recorded by an earlier version are made on first use, which is a
        // write: it waits its turn. Once made, reading them waits for nobody.
        try (FileChannel lockChannel = openLock();
            FileLock lock = acquire(lockChannel)) {
          if (lock != null) {
            store.buildUsageIfMissing();
          }
        }
      }
      if (!positional.isEmpty()) {
        sessions = positional.size();
        for (String sessionId : positional) {
          rows.addAll(store.usage(sessionId));
        }
      } else {
        List<SessionRecord> listed = listed(store);
        sessions = listed.size();
        Map<List<String>, UsageRecord> totals = new LinkedHashMap<>();
        for (SessionRecord session : listed) {
          for (UsageRecord u : store.usage(session.sessionId())) {
            UsageRecord total = UsageRecord.of(null, u.accountId(), u.model(), u.counters());
            totals.merge(List.of(u.accountId(), u.model()), total, UsageRecord::plus);
          }
        }
        rows.addAll(totals.values());
        rows.sort(java.util.Comparator.comparing(UsageRecord::accountId).thenComparing(UsageRecord::model));
      }
    }
    if (options.containsKey("json")) {
      ArrayNode array = JSON.createArrayNode();
      rows.forEach(
          row -> {
            ObjectNode node = JSON.valueToTree(row);
            java.util.OptionalDouble cost = dev.ccrec.model.Pricing.cost(row);
            if (cost.isPresent()) {
              node.put("costUsd", cost.getAsDouble());
            } else {
              node.putNull("costUsd");
            }
            array.add(node);
          });
      out.println(array.toPrettyString());
      return 0;
    }
    boolean perSession = !positional.isEmpty();
    usageTable(rows, perSession ? "session" : "account", sessions + (sessions == 1 ? " session" : " sessions"));
    return 0;
  }

  /** Thinking tokens are part of the output, shown beside it; "web" is searches and fetches together. */
  private void usageTable(List<UsageRecord> rows, String scope, String totalOf) {
    boolean perSession = scope.equals("session");
    int scopeWidth = Math.max(scope.length(), "total".length());
    int modelWidth = Math.max("model".length(), totalOf.length());
    for (UsageRecord row : rows) {
      scopeWidth = Math.max(scopeWidth, (perSession ? row.sessionId() : row.accountId()).length());
      modelWidth = Math.max(modelWidth, row.model().length());
    }
    String format =
        "%-" + scopeWidth + "s  %-" + modelWidth + "s  %8s  %11s  %11s  %11s  %13s  %13s  %5s  %10s%n";
    out.printf(format, scope, "model", "messages", "input", "output", "thinking", "cache read", "cache write", "web", "cost (USD)");
    UsageRecord total = UsageRecord.of(null, null, null, new long[UsageRecord.COUNTERS]);
    double totalCost = 0;
    boolean totalPartial = false;
    for (UsageRecord row : rows) {
      java.util.OptionalDouble cost = dev.ccrec.model.Pricing.cost(row);
      // A row with no tokens needs no price; one with tokens and no known price makes the total a floor.
      if (cost.isPresent()) {
        totalCost += cost.getAsDouble();
      } else if (row.inputTokens() + row.outputTokens() + row.cacheReadTokens() + row.cacheCreationTokens() > 0) {
        totalPartial = true;
      }
      usageRow(format, perSession ? row.sessionId() : row.accountId(), row.model(), row, money(cost));
      total = total.plus(row);
    }
    usageRow(format, "total", totalOf, total, money(java.util.OptionalDouble.of(totalCost)) + (totalPartial ? "+" : ""));
    out.println("cost: an estimate at Anthropic list prices; \"-\" is a model with no known price.");
  }

  private static String money(java.util.OptionalDouble usd) {
    return usd.isPresent() ? String.format(java.util.Locale.ROOT, "$%,.2f", usd.getAsDouble()) : "-";
  }

  private void usageRow(String format, String scope, String model, UsageRecord row, String cost) {
    out.printf(
        format,
        scope,
        model,
        grouped(row.messages()),
        grouped(row.inputTokens()),
        grouped(row.outputTokens()),
        grouped(row.thinkingTokens()),
        grouped(row.cacheReadTokens()),
        grouped(row.cacheCreationTokens()),
        grouped(row.webSearchRequests() + row.webFetchRequests()),
        cost);
  }

  /**
   * One session at a glance: what its row says, what Claude Code wrote down about its cost, and what
   * its records add up to — turns, stops, errors, tools, usage.
   */
  private int summary() throws IOException {
    if (positional.size() != 1) {
      throw new UsageException("summary needs exactly one session id");
    }
    String sessionId = positional.get(0);
    String accountId =
        options.containsKey("account")
            ? options.get("account")
            : System.getenv("CCREC_IDENTITY_JSON") == null ? null : account(identity().path("account")).accountId();
    java.util.Optional<SessionRecord> session;
    List<MessageRecord> messages;
    List<UsageRecord> usage;
    try (RecordStore store = openStore()) {
      session = store.session(sessionId, accountId);
      messages = store.messages(sessionId);
      usage = store.usage(sessionId);
    }
    if (session.isEmpty() && messages.isEmpty()) {
      out.printf("%s  not recorded%n", sessionId);
      return 1;
    }

    ObjectNode summary = SessionSummary.of(sessionId, session, messages, usage);
    if (options.containsKey("json")) {
      out.println(summary.toPrettyString());
      return 0;
    }
    summary.fields()
        .forEachRemaining(
            field -> {
              JsonNode value = field.getValue();
              String name = field.getKey();
              if (name.equals("tools") || name.equals("usage") || value.isEmpty() && value.isContainerNode()) {
                return;
              }
              String shown;
              if (value.isObject()) {
                List<String> parts = new ArrayList<>();
                value.fields().forEachRemaining(part -> parts.add(part.getKey() + " " + part.getValue().asText()));
                shown = String.join(", ", parts);
              } else if (value.isArray()) {
                List<String> parts = new ArrayList<>();
                value.forEach(part -> parts.add(part.asText()));
                shown = String.join(", ", parts);
              } else if (name.endsWith("Ms")) {
                name = name.substring(0, name.length() - "Ms".length());
                shown = duration(value.asLong());
              } else if (name.equals("costUsd")) {
                shown = String.format("$%.2f (as Claude Code last wrote it down)", value.asDouble());
              } else if (name.endsWith("At")) {
                shown = TIME.format(Instant.parse(value.asText()));
              } else {
                shown = value.asText();
              }
              out.printf("%-20s  %s%n", name.replaceAll("([A-Z])", " $1").toLowerCase(java.util.Locale.ROOT), shown);
            });
    JsonNode tools = summary.path("tools");
    if (!tools.isEmpty()) {
      int width = 4;
      for (JsonNode tool : tools) {
        width = Math.max(width, tool.path("tool").asText().length());
      }
      out.printf("%n%-" + width + "s  %6s  %6s%n", "tool", "calls", "errors");
      for (JsonNode tool : tools) {
        out.printf(
            "%-" + width + "s  %6d  %6d%n", tool.path("tool").asText(), tool.path("calls").asLong(), tool.path("errors").asLong());
      }
    }
    if (!usage.isEmpty()) {
      out.println();
      usageTable(usage, "session", "1 session");
    }
    return 0;
  }

  private static String duration(long millis) {
    long seconds = Math.round(millis / 1000.0);
    if (seconds < 60) {
      return seconds + "s";
    }
    return seconds < 3600
        ? String.format("%dm%02ds", seconds / 60, seconds % 60)
        : String.format("%dh%02dm%02ds", seconds / 3600, seconds % 3600 / 60, seconds % 60);
  }

  private static String grouped(long value) {
    return String.format("%,d", value);
  }

  private int show() throws IOException {
    if (positional.size() != 1) {
      throw new UsageException("show needs exactly one session id");
    }
    Set<String> kinds =
        options.containsKey("kind") ? Set.copyOf(Arrays.asList(options.get("kind").split(","))) : null;
    boolean full = options.containsKey("full");
    boolean json = options.containsKey("json");
    ArrayNode array = JSON.createArrayNode();
    try (RecordStore store = openStore()) {
      for (MessageRecord m : store.messages(positional.get(0))) {
        if (kinds != null && !kinds.contains(m.kind())) {
          continue;
        }
        String body = full ? store.content(m.contentHash()).orElse(m.preview()) : m.preview();
        if (json) {
          ObjectNode node = JSON.valueToTree(m);
          if (full) {
            node.put("content", body);
          }
          array.add(node);
          continue;
        }
        out.printf(
            "--- [%s] %s%s%s  line %d.%d  %s  %d bytes%s%n",
            m.agentId(),
            m.kind(),
            m.subtype() != null ? "/" + m.subtype() : "",
            m.toolName() != null ? " " + m.toolName() : "",
            m.lineNo(),
            m.blockNo(),
            m.ts() != null ? TIME.format(Instant.ofEpochMilli(m.ts())) : "-",
            m.contentBytes(),
            spent(m));
        out.println(full || body.length() <= 400 ? body : body.substring(0, 400) + " …");
      }
    }
    if (json) {
      out.println(array.toPrettyString());
    }
    return 0;
  }

  /** The model and tokens of the API message, on the record that carries them. */
  private static String spent(MessageRecord m) {
    if (m.inputTokens() == null && m.outputTokens() == null) {
      return "";
    }
    return String.format(
        "  %s  in=%d out=%d cache read=%d write=%d",
        m.model() != null ? m.model() : UsageRecord.UNKNOWN_MODEL,
        m.inputTokens() == null ? 0 : m.inputTokens(),
        m.outputTokens() == null ? 0 : m.outputTokens(),
        m.cacheReadTokens() == null ? 0 : m.cacheReadTokens(),
        m.cacheCreationTokens() == null ? 0 : m.cacheCreationTokens());
  }

  /**
   * Writes sessions' conversations as Markdown: into the directory {@code --out} names (the current
   * one by default), one file each, or for a single session into the {@code .md} file it names, or
   * with {@code --out -} to standard output.
   */
  private int export() throws IOException {
    if (positional.isEmpty()) {
      throw new UsageException("export needs at least one session id");
    }
    String lang = options.getOrDefault("lang", "en");
    if (!Set.of("en", "ja").contains(lang)) {
      throw new UsageException("--lang needs en or ja, not \"" + lang + "\"");
    }
    SessionMarkdown.Options exportOptions =
        new SessionMarkdown.Options(
            !options.containsKey("no-thinking"),
            !options.containsKey("no-tools"),
            number("max-output", String.valueOf(SessionMarkdown.Options.DEFAULT_MAX_TOOL_CHARS)),
            lang,
            ZoneId.systemDefault());
    String target = options.getOrDefault("out", ".");
    boolean toStdout = target.equals("-");
    boolean toFile = !toStdout && target.endsWith(".md") && !Files.isDirectory(Path.of(target));
    if (toFile && positional.size() > 1) {
      throw new UsageException("--out names one file; give a directory to export several sessions");
    }
    String accountId =
        options.containsKey("account")
            ? options.get("account")
            : System.getenv("CCREC_IDENTITY_JSON") == null ? null : account(identity().path("account")).accountId();
    int missing = 0;
    try (RecordStore store = openStore()) {
      for (String sessionId : positional) {
        java.util.Optional<SessionRecord> session = store.session(sessionId, accountId);
        List<MessageRecord> messages = store.messages(sessionId);
        if (session.isEmpty() && messages.isEmpty()) {
          missing++;
          System.err.printf("%s  not recorded%n", sessionId);
          continue;
        }
        String markdown = SessionMarkdown.of(sessionId, session, messages, store::content, exportOptions);
        if (toStdout) {
          out.print(markdown);
          continue;
        }
        Path file =
            toFile
                ? Path.of(target)
                : Path.of(target).resolve(SessionMarkdown.fileName(sessionId, session, exportOptions.zone()));
        if (file.toAbsolutePath().getParent() != null) {
          Files.createDirectories(file.toAbsolutePath().getParent());
        }
        Files.writeString(file, markdown, StandardCharsets.UTF_8);
        out.printf("%s  exported to %s%n", sessionId, file);
      }
    }
    return missing == 0 ? 0 : 1;
  }

  /**
   * Serves the browser UI until the process is stopped. The address it prints carries the token of
   * this run; the launcher opens it.
   */
  private int ui() throws IOException {
    int port = number("port", "4127");
    byte[] random = new byte[24];
    new java.security.SecureRandom().nextBytes(random);
    String token = java.util.HexFormat.of().formatHex(random);
    String accountId =
        System.getenv("CCREC_IDENTITY_JSON") == null ? null : account(identity().path("account")).accountId();
    try (RecordStore store = openStore()) {
      UiServer server;
      // What only the launcher can tell: its version, and whether the hooks are installed.
      String launcher = System.getenv("CCREC_UI_INFO");
      ObjectNode info =
          launcher == null || launcher.isBlank() ? JSON.createObjectNode() : (ObjectNode) JSON.readTree(launcher);
      if (System.getenv("CCREC_IDENTITY_JSON") != null) {
        // Where this machine's ingest positions are, for deleting a session that has no row to say.
        info.put("hostId", text(identity(), "host_id"));
      }
      try {
        server = new UiServer(store, accountId, port, token, home, config, info);
      } catch (java.net.BindException e) {
        throw new UsageException("port " + port + " is in use; choose another with --port");
      }
      try (server) {
        server.start();
        out.println("ccrec ui: " + server.url());
        out.println("Ctrl-C stops it.");
        new java.util.concurrent.CountDownLatch(1).await();
      } catch (InterruptedException e) {
        Thread.currentThread().interrupt();
      }
    }
    return 0;
  }

  /**
   * Runs the local API daemon for the native macOS app: binds an ephemeral loopback port, prints a
   * single JSON handshake line to stdout, writes {@code <home>/run/daemon.json} (0600) for hook
   * notifications, and exits cleanly when stdin closes (parent process exited) or on SIGTERM.
   */
  private int daemon() throws IOException {
    int port = number("port", "0");
    byte[] random = new byte[24];
    new java.security.SecureRandom().nextBytes(random);
    String token = java.util.HexFormat.of().formatHex(random);
    String accountId = currentAccountOrNull();
    Path daemonFile = home.resolve("run").resolve("daemon.json");
    try (RecordStore store = openStore()) {
      String launcher = System.getenv("CCREC_UI_INFO");
      ObjectNode info =
          launcher == null || launcher.isBlank() ? JSON.createObjectNode() : (ObjectNode) JSON.readTree(launcher);
      if (System.getenv("CCREC_IDENTITY_JSON") != null) {
        info.put("hostId", text(identity(), "host_id"));
      }
      UiServer.IngestHandler ingestHandler =
          sessionId -> {
            try (FileChannel lockChannel = openLock();
                FileLock lock = IngestLock.acquire(lockChannel, 10_000)) {
              if (lock == null) {
                SpoolQueue.Status queue = SpoolQueue.of(home.resolve("spool"));
                return new UiServer.IngestResult(0, 0, queue.waiting());
              }
              store.buildUsageIfMissing();
              IngestRun run = ingestWithOpenStore(store, sessionId);
              String cacheAccount = run.lastAccountId() != null ? run.lastAccountId() : accountId;
              SummaryCache.write(home, store, cacheAccount);
              SpoolQueue.Status queue = SpoolQueue.of(home.resolve("spool"));
              return new UiServer.IngestResult(run.ingested(), run.failed(), queue.waiting());
            }
          };
      UiServer.ImportHandler importHandler =
          paths -> importPathsWithOpenStore(store, paths);
      UiServer server;
      try {
        server = new UiServer(store, accountId, port, token, home, config, info, ingestHandler, importHandler);
      } catch (java.net.BindException e) {
        throw new UsageException("port " + port + " is in use; choose another with --port");
      }
      java.util.concurrent.CountDownLatch stop = new java.util.concurrent.CountDownLatch(1);
      Thread stdinWatcher =
          new Thread(
              () -> {
                try {
                  while (System.in.read() != -1) {
                    // Parent keeps stdin open until it wants the daemon to exit.
                  }
                } catch (IOException ignored) {
                  // Stream closed.
                } finally {
                  stop.countDown();
                }
              },
              "ccrec-daemon-stdin");
      stdinWatcher.setDaemon(true);
      Thread shutdownHook = new Thread(stop::countDown, "ccrec-daemon-shutdown");
      Runtime.getRuntime().addShutdownHook(shutdownHook);
      try (server) {
        server.start();
        ObjectNode handshake = JSON.createObjectNode();
        handshake.put("port", server.port());
        handshake.put("token", token);
        handshake.put("pid", ProcessHandle.current().pid());
        handshake.put("protocolVersion", 1);
        SummaryCache.writeOwnerOnlyAtomic(daemonFile, JSON.writeValueAsBytes(handshake));
        SummaryCache.write(home, store, accountId);
        out.println(JSON.writeValueAsString(handshake));
        out.flush();
        stdinWatcher.start();
        stop.await();
      } catch (InterruptedException e) {
        Thread.currentThread().interrupt();
      } finally {
        try {
          Files.deleteIfExists(daemonFile);
        } catch (IOException ignored) {
          // Best-effort cleanup.
        }
        try {
          Runtime.getRuntime().removeShutdownHook(shutdownHook);
        } catch (IllegalStateException ignored) {
          // JVM is already shutting down.
        }
      }
    }
    return 0;
  }

  private String currentAccountOrNull() throws IOException {
    return System.getenv("CCREC_IDENTITY_JSON") == null ? null : account(identity().path("account")).accountId();
  }

  /** Imports transcript files or directories (including nested project dirs under ~/.claude/projects). */
  private UiServer.ImportResult importPathsWithOpenStore(RecordStore store, List<String> rawPaths) throws IOException {
    List<Path> transcripts = new ArrayList<>();
    List<String> errors = new ArrayList<>();
    for (String raw : rawPaths) {
      Path path = Path.of(raw);
      if (Files.isRegularFile(path) && raw.endsWith(".jsonl")) {
        transcripts.add(path);
      } else if (Files.isDirectory(path)) {
        try (var stream = Files.walk(path, 2)) {
          stream
              .filter(Files::isRegularFile)
              .filter(p -> p.getFileName().toString().endsWith(".jsonl"))
              .filter(p -> !p.getParent().getFileName().toString().equals("subagents"))
              .forEach(transcripts::add);
        }
      } else {
        errors.add("not found: " + raw);
      }
    }
    int imported = 0;
    int skipped = 0;
    int failed = errors.size();
    JsonNode idNode = identity();
    Account acc = account(idNode.path("account"));
    String hostId = idNode.path("host_id").asText("unknown-host");
    try (FileChannel lockChannel = openLock();
        FileLock lock = IngestLock.acquire(lockChannel, 15_000)) {
      if (lock == null) {
        errors.add("another ccrec process is writing; try again");
        return new UiServer.ImportResult(0, 0, Math.max(1, failed), errors);
      }
      store.buildUsageIfMissing();
      Ingester ingester = ingester(store, hostId);
      for (Path transcript : transcripts) {
        try {
          if (optedOut(transcript)) {
            skipped++;
            continue;
          }
          String name = transcript.getFileName().toString();
          String sessionId = Account.keySafe(name.substring(0, name.length() - ".jsonl".length()));
          Ingester.Summary summary = ingester.ingestSession(transcript, sessionId, acc);
          if (summary.messages() > 0 || summary.lines() > 0) {
            imported++;
          } else {
            skipped++;
          }
        } catch (IOException | RuntimeException e) {
          failed++;
          errors.add(transcript.getFileName() + ": " + e.getMessage());
        }
      }
      SummaryCache.write(home, store, acc.accountId());
    }
    return new UiServer.ImportResult(imported, skipped, failed, errors);
  }

  // ---- plumbing -------------------------------------------------------------------------------

  /** For a command that writes, and holds the lock: brings a store an earlier version left up to date. */
  private RecordStore openStoreForWriting() throws IOException {
    RecordStore store = openStore();
    try {
      store.buildUsageIfMissing();
      return store;
    } catch (RuntimeException e) {
      store.close();
      throw e;
    }
  }

  private RecordStore openStore() throws IOException {
    if (!Files.isRegularFile(config)) {
      throw new UsageException("no ScalarDB configuration at " + config);
    }
    Properties properties = new Properties();
    try (InputStream in = Files.newInputStream(config)) {
      properties.load(in);
    }
    try {
      return new ScalarDbRecordStore(properties);
    } catch (NoClassDefFoundError e) {
      // Only the drivers for SQLite and PostgreSQL are bundled.
      throw new UsageException(
          "the driver for this database is not bundled (" + e.getMessage() + " is missing); put its JAR in "
              + home.resolve("drivers") + " and run this again");
    }
  }

  private JsonNode settings() throws IOException {
    Path file = home.resolve("config.json");
    return Files.isRegularFile(file) ? JSON.readTree(Files.readString(file)) : JSON.createObjectNode();
  }

  /** The caller's identity, resolved by the launcher: {@code {"host_id": …, "account": {…}}}. */
  private static JsonNode identity() throws IOException {
    String value = System.getenv("CCREC_IDENTITY_JSON");
    if (value == null || value.isBlank()) {
      throw new UsageException("CCREC_IDENTITY_JSON is not set; run this through the ccrec launcher");
    }
    return JSON.readTree(value);
  }

  private static Account account(JsonNode node) {
    String id = node.path("account_id").asText("");
    if (id.isEmpty()) {
      throw new UsageException("the identity has no account_id");
    }
    return new Account(
        id,
        text(node, "email"),
        text(node, "display_name"),
        text(node, "org_id"),
        text(node, "org_name"),
        text(node, "auth_method"));
  }

  private static String text(JsonNode node, String field) {
    String value = node.path(field).asText("");
    return value.isEmpty() ? null : value;
  }

  private FileChannel openLock() throws IOException {
    return IngestLock.open(home);
  }

  private static FileLock acquire(FileChannel channel) throws IOException {
    return IngestLock.acquire(channel, LOCK_WAIT_MILLIS);
  }

  static final class UsageException extends RuntimeException {
    UsageException(String message) {
      super(message);
    }
  }
}
