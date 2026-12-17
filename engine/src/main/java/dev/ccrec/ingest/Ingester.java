package dev.ccrec.ingest;

import dev.ccrec.content.ContentCodec;
import dev.ccrec.model.Account;
import dev.ccrec.model.IngestState;
import dev.ccrec.model.MessageRecord;
import dev.ccrec.model.SessionRecord;
import dev.ccrec.redact.Redactor;
import dev.ccrec.store.RecordStore;
import dev.ccrec.sync.Syncer;
import dev.ccrec.transcript.TranscriptParser;
import java.io.BufferedInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.UncheckedIOException;
import java.nio.channels.Channels;
import java.nio.channels.FileChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.DirectoryStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * Reads a session's transcript files incrementally into a {@link RecordStore}.
 *
 * <p>Only complete lines past the stored offset are read, and each batch commits its records together
 * with the new offset and the session row, so an interrupted or repeated run neither loses nor
 * duplicates anything, and no recorded line is left without its session.
 */
public final class Ingester {

  private static final int BATCH_LINES = 50;
  private static final int BATCH_CHARS = 1_000_000;
  private static final int PREVIEW_CHARS = 1000;
  /** Past this many characters of URLs, a further pull request is recorded each time it is linked. */
  private static final int PR_URLS_CHARS = 3000;

  private final RecordStore store;
  private final Redactor redactor;
  private final Syncer syncer;
  private final boolean recordThinking;
  private final Set<String> excluded;
  private final String hostId;
  private final Pauses pauses;
  private final TranscriptParser parser = new TranscriptParser();

  public record Summary(String sessionId, int files, int lines, int messages) {}

  public Ingester(
      RecordStore store, Redactor redactor, Syncer syncer, boolean recordThinking, String hostId) {
    this(store, redactor, syncer, recordThinking, hostId, Set.of(), Pauses.NONE);
  }

  /**
   * @param excluded what is not to be recorded: a kind ({@code thinking}), or a kind and subtype
   *     ({@code context/hook_success})
   * @param pauses when recording was paused: what was said then is read past
   */
  public Ingester(
      RecordStore store,
      Redactor redactor,
      Syncer syncer,
      boolean recordThinking,
      String hostId,
      Set<String> excluded,
      Pauses pauses) {
    this.store = store;
    this.redactor = redactor;
    this.syncer = syncer;
    this.recordThinking = recordThinking;
    this.hostId = Account.keySafe(hostId);
    this.excluded = Set.copyOf(excluded);
    this.pauses = pauses;
  }

  /**
   * Ingests the main transcript and the sub-agent transcripts stored beside it.
   *
   * @param caller whose session this is, unless it already has records: a session stays with the
   *     account that first recorded it, whoever is logged in when the rest of it is read
   */
  public Summary ingestSession(Path transcript, String sessionId, Account caller) {
    Account account = store.sessionAccount(sessionId).flatMap(store::account).orElse(caller);
    store.upsertAccount(account, System.currentTimeMillis());

    SessionMeta meta = new SessionMeta(firstTimestamp(transcript));
    FileResult main = ingestFile(transcript, sessionId, MessageRecord.MAIN_AGENT, account, meta);
    int files = 1;
    int lines = main.lines;
    int messages = main.messages;

    Path subagents = transcript.resolveSibling(sessionId).resolve("subagents");
    if (Files.isDirectory(subagents)) {
      try (DirectoryStream<Path> stream = Files.newDirectoryStream(subagents, "agent-*.jsonl")) {
        for (Path file : stream) {
          String name = file.getFileName().toString();
          String agentId = Account.keySafe(name.substring("agent-".length(), name.length() - ".jsonl".length()));
          FileResult result = ingestFile(file, sessionId, agentId, account, null);
          files++;
          lines += result.lines;
          messages += result.messages;
        }
      } catch (IOException e) {
        throw new UncheckedIOException(e);
      }
    }

    if (lines > 0 && meta.startedAt != null) {
      syncer.sessionUpdated(account.accountId(), sessionId);
    }
    return new Summary(sessionId, files, lines, messages);
  }

  /** What the main transcript says about its session, gathered from the lines read so far. */
  private final class SessionMeta {
    /** The session's start: the first timestamp in its main transcript, the same on every run. */
    final Long startedAt;

    String cwd;
    String gitBranch;
    String version;
    String model;
    String title;
    Long lastTs;
    String entrypoint;
    TranscriptParser.Cost cost;
    /** Whether a line was kept: a session that was all said during a pause leaves no row. */
    boolean observed;

    SessionMeta(Long startedAt) {
      this.startedAt = startedAt;
    }

    /**
     * The session row as known so far, or null while there is nothing to record of the session, or no
     * timestamp in the transcript to key it by.
     * Fields no line has mentioned in this run are null, which leaves the stored value in place.
     */
    SessionRecord record(String sessionId, Account account) {
      if (startedAt == null || !observed) {
        return null;
      }
      return new SessionRecord(
          account.accountId(),
          startedAt,
          sessionId,
          account.orgId(),
          hostId,
          cwd,
          gitBranch,
          version,
          model,
          title,
          lastTs,
          entrypoint,
          cost == null ? null : cost.usd(),
          cost == null ? null : cost.apiMillis(),
          cost == null ? null : cost.toolMillis(),
          cost == null ? null : cost.linesAdded(),
          cost == null ? null : cost.linesRemoved());
    }

    void observe(TranscriptParser.Line line) {
      observed = true;
      cwd = line.cwd() != null ? line.cwd() : cwd;
      gitBranch = line.gitBranch() != null ? line.gitBranch() : gitBranch;
      version = line.version() != null ? line.version() : version;
      model = line.model() != null ? line.model() : model;
      title = line.title() != null ? line.title() : title;
      entrypoint = line.entrypoint() != null ? line.entrypoint() : entrypoint;
      // Running totals: the last one written is the session's.
      cost = line.cost() != null ? line.cost() : cost;
      if (line.ts() != null && (lastTs == null || line.ts() > lastTs)) {
        lastTs = line.ts();
      }
    }
  }

  private record FileResult(int lines, int messages) {}

  /**
   * @param meta the session's metadata when {@code file} is its main transcript, which then writes
   *     the session row with every batch; null for a sub-agent's transcript
   */
  private FileResult ingestFile(
      Path file, String sessionId, String agentId, Account account, SessionMeta meta) {
    String absolute = file.toAbsolutePath().normalize().toString();
    String pathHash = ContentCodec.hash(absolute);
    IngestState state =
        store.ingestState(hostId, pathHash).orElse(new IngestState(hostId, pathHash, absolute, 0, 0, null, null));

    long position = state.offset();
    int lineNo = state.lineNo();
    String usageMessageId = state.usageMessageId();
    Set<String> prUrls = new LinkedHashSet<>();
    if (state.prUrls() != null) {
      prUrls.addAll(List.of(state.prUrls().split("\n")));
    }
    // What a line with no record to put it on says about itself, for the next line of its API message.
    String carried = null;
    String carriedMessageId = null;
    Boolean paused = null;

    List<MessageRecord> batch = new ArrayList<>();
    Map<String, String> contents = new LinkedHashMap<>();
    int batchLines = 0;
    int batchChars = 0;
    int totalLines = 0;
    int totalMessages = 0;

    try (FileChannel channel = FileChannel.open(file, StandardOpenOption.READ)) {
      if (channel.size() < position) {
        // The file was replaced by a shorter one: read it again from the start.
        position = 0;
        lineNo = 0;
        usageMessageId = null;
        prUrls.clear();
      }
      // Read as a stream, a batch at a time: a first import can be a transcript of any size, and only
      // the line being read and the batch being built are held in memory.
      InputStream in = new BufferedInputStream(Channels.newInputStream(channel.position(position)), 1 << 16);
      ByteArrayOutputStream pending = new ByteArrayOutputStream();
      long start = position;
      long read = position;
      for (int next = in.read(); next >= 0; next = in.read()) {
        read++;
        if (next != '\n') {
          pending.write(next);
          continue;
        }
        // Whatever follows the last newline is a line Claude Code is still writing; it stays unread.
        position = read;
        String raw = pending.toString(StandardCharsets.UTF_8).strip();
        pending.reset();
        lineNo++;
        totalLines++;
        batchLines++;
        if (!raw.isEmpty()) {
          TranscriptParser.Line line = parser.parse(raw);
          // A line that does not say when it was written goes with the one before it.
          if (line.ts() != null) {
            paused = pauses.cover(line.ts());
          } else if (paused == null) {
            Long before = lastTimestamp(file, start);
            before = before != null ? before : firstTimestamp(file);
            paused = before != null && pauses.cover(before);
          }
          if (meta != null && !paused) {
            meta.observe(line);
          }
          // One API message is written as several lines, each repeating its usage: it is recorded on
          // the first block kept for the message, and on no later line of the same message.
          TranscriptParser.Usage usage =
              line.messageId() != null && line.messageId().equals(usageMessageId) ? null : line.usage();
          // What the line says about itself goes, like the usage, on the first block kept for it.
          String attributes = line.attributes();
          // Other records may be written between two lines of one message; another message ends it.
          if (carried != null && line.messageId() != null) {
            if (carriedMessageId.equals(line.messageId())) {
              attributes = TranscriptParser.merge(carried, attributes);
            }
            carried = null;
          }
          attributes = attributes == null ? null : redactor.redact(attributes);
          int blockNo = 0;
          for (TranscriptParser.Block block : paused ? List.<TranscriptParser.Block>of() : line.blocks()) {
            int thisBlock = blockNo++;
            if (!recordThinking && block.kind().equals(TranscriptParser.THINKING)) {
              continue;
            }
            if (excluded.contains(block.kind()) || excluded.contains(block.kind() + "/" + block.subtype())) {
              continue;
            }
            if (block.kind().equals(TranscriptParser.PR_LINK)) {
              if (prUrls.contains(block.text())) {
                continue;
              }
              remember(prUrls, block.text());
            }
            String text = redactor.redact(block.text());
            String hash = ContentCodec.hash(text);
            if (contents.putIfAbsent(hash, text) == null) {
              batchChars += text.length();
            }
            TranscriptParser.Usage recorded = usage;
            if (recorded != null) {
              usage = null;
              usageMessageId = line.messageId();
            }
            String said = attributes;
            attributes = null;
            batch.add(
                new MessageRecord(
                    sessionId,
                    agentId,
                    lineNo,
                    thisBlock,
                    account.accountId(),
                    block.kind(),
                    block.subtype(),
                    line.ts(),
                    line.uuid(),
                    line.parentUuid(),
                    line.messageId(),
                    line.model(),
                    block.toolName(),
                    block.toolUseId(),
                    hash,
                    text.getBytes(StandardCharsets.UTF_8).length,
                    preview(text),
                    recorded == null ? null : recorded.input(),
                    recorded == null ? null : recorded.output(),
                    recorded == null ? null : recorded.cacheRead(),
                    recorded == null ? null : recorded.cacheCreation(),
                    recorded == null ? null : recorded.thinking(),
                    recorded == null ? null : recorded.cacheCreation5m(),
                    recorded == null ? null : recorded.cacheCreation1h(),
                    recorded == null ? null : recorded.webSearches(),
                    recorded == null ? null : recorded.webFetches(),
                    said));
          }
          // A thinking block whose text is withheld leaves no record, yet its line is the one that
          // says how long the thinking took: the next line of the same message says it instead.
          if (attributes != null && line.messageId() != null && !paused) {
            carried = attributes;
            carriedMessageId = line.messageId();
          }
        }
        if (batchLines >= BATCH_LINES || batchChars >= BATCH_CHARS) {
          store.writeBatch(
              batch,
              contents,
              new IngestState(hostId, pathHash, absolute, position, lineNo, usageMessageId, joined(prUrls)),
              meta == null ? null : meta.record(sessionId, account));
          totalMessages += batch.size();
          batch = new ArrayList<>();
          contents = new LinkedHashMap<>();
          batchLines = 0;
          batchChars = 0;
        }
      }
    } catch (IOException e) {
      throw new UncheckedIOException(e);
    }
    if (batchLines > 0) {
      store.writeBatch(
          batch,
          contents,
          new IngestState(hostId, pathHash, absolute, position, lineNo, usageMessageId, joined(prUrls)),
          meta == null ? null : meta.record(sessionId, account));
      totalMessages += batch.size();
    }
    return new FileResult(totalLines, totalMessages);
  }

  private static void remember(Set<String> prUrls, String url) {
    if (!url.contains("\n") && (prUrls.isEmpty() ? 0 : joined(prUrls).length()) + url.length() < PR_URLS_CHARS) {
      prUrls.add(url);
    }
  }

  private static String joined(Set<String> prUrls) {
    return prUrls.isEmpty() ? null : String.join("\n", prUrls);
  }

  private Long firstTimestamp(Path transcript) {
    try (var reader = Files.newBufferedReader(transcript, StandardCharsets.UTF_8)) {
      String raw;
      while ((raw = reader.readLine()) != null) {
        if (raw.isBlank()) {
          continue;
        }
        Long ts = parser.parse(raw).ts();
        if (ts != null) {
          return ts;
        }
      }
      return null;
    } catch (IOException e) {
      throw new UncheckedIOException(e);
    }
  }

  /** The last timestamp in the part of the file before {@code end}, read from its end backwards. */
  private Long lastTimestamp(Path file, long end) throws IOException {
    try (FileChannel channel = FileChannel.open(file, StandardOpenOption.READ)) {
      for (long size = 1 << 16; end > 0; size *= 8) {
        long from = Math.max(0, end - size);
        InputStream in = Channels.newInputStream(channel.position(from));
        String[] lines = new String(in.readNBytes((int) (end - from)), StandardCharsets.UTF_8).split("\n");
        // The first one is cut off, unless the file starts with it.
        for (int i = lines.length - 1; i >= (from == 0 ? 0 : 1); i--) {
          Long ts = lines[i].isBlank() ? null : parser.parse(lines[i].strip()).ts();
          if (ts != null) {
            return ts;
          }
        }
        if (from == 0 || size > Integer.MAX_VALUE / 8) {
          break;
        }
      }
      return null;
    }
  }

  static String preview(String text) {
    if (text.length() <= PREVIEW_CHARS) {
      return text;
    }
    int end = Character.isHighSurrogate(text.charAt(PREVIEW_CHARS - 1)) ? PREVIEW_CHARS - 1 : PREVIEW_CHARS;
    return text.substring(0, end);
  }
}
