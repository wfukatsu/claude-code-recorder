package dev.ccrec.cli;

import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ArrayNode;
import com.fasterxml.jackson.databind.node.ObjectNode;
import dev.ccrec.model.Account;
import dev.ccrec.model.Pricing;
import dev.ccrec.model.SessionRecord;
import dev.ccrec.model.UsageRecord;
import dev.ccrec.store.RecordStore;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.nio.file.attribute.PosixFilePermissions;
import java.time.Instant;
import java.time.LocalDate;
import java.time.ZoneId;
import java.util.List;
import java.util.OptionalDouble;

/**
 * Lightweight summary cache written to {@code <home>/run/summary-cache.json} so the macOS menu bar
 * can show today's totals and recent sessions without waking the JVM in low-memory mode.
 */
public final class SummaryCache {

  private static final ObjectMapper JSON = new ObjectMapper();
  private static final int RECENT_LIMIT = 5;
  private static final int SCAN_LIMIT = 200;

  private SummaryCache() {}

  public static Path file(Path home) {
    return home.resolve("run").resolve("summary-cache.json");
  }

  /**
   * Recomputes and atomically writes the cache for {@code accountId} (or the first known account
   * when null). Failures are non-fatal to callers that record or delete.
   */
  public static void write(Path home, RecordStore store, String accountId) {
    if (home == null || store == null) {
      return;
    }
    try {
      String targetAccount = accountId;
      if (targetAccount == null || targetAccount.isBlank()) {
        List<Account> accounts = store.accounts();
        if (accounts.isEmpty()) {
          return;
        }
        targetAccount = accounts.get(0).accountId();
      }
      ZoneId zone = ZoneId.systemDefault();
      long startOfToday = LocalDate.now(zone).atStartOfDay(zone).toInstant().toEpochMilli();

      List<SessionRecord> sessions = store.sessions(targetAccount, SCAN_LIMIT);
      int todaySessions = 0;
      long todayMessages = 0;
      long todayInput = 0;
      long todayOutput = 0;
      double todayEstCost = 0;
      boolean todayHasEstCost = false;
      double todayCost = 0;
      boolean todayHasCost = false;

      ArrayNode recent = JSON.createArrayNode();
      for (int i = 0; i < sessions.size(); i++) {
        SessionRecord s = sessions.get(i);
        boolean isToday = s.startedAt() >= startOfToday;
        boolean inRecent = i < RECENT_LIMIT;
        if (!isToday && !inRecent) {
          break;
        }
        List<UsageRecord> usage = store.usage(s.sessionId());
        long messages = 0;
        long input = 0;
        long output = 0;
        double estCost = 0;
        boolean priced = false;
        for (UsageRecord u : usage) {
          messages += u.messages();
          input += u.inputTokens() + u.cacheReadTokens() + u.cacheCreationTokens();
          output += u.outputTokens();
          OptionalDouble c = Pricing.cost(u);
          if (c.isPresent()) {
            estCost += c.getAsDouble();
            priced = true;
          }
        }
        if (isToday) {
          todaySessions++;
          todayMessages += messages;
          todayInput += input;
          todayOutput += output;
          if (priced) {
            todayEstCost += estCost;
            todayHasEstCost = true;
          }
          if (s.costUsd() != null) {
            todayCost += s.costUsd();
            todayHasCost = true;
          }
        }
        if (inRecent) {
          ObjectNode item = recent.addObject();
          item.put("sessionId", s.sessionId());
          if (s.title() != null) {
            item.put("title", s.title());
          }
          if (s.projectPath() != null) {
            item.put("projectPath", s.projectPath());
          }
          if (s.gitBranch() != null) {
            item.put("gitBranch", s.gitBranch());
          }
          if (s.model() != null) {
            item.put("model", s.model());
          }
          item.put("startedAt", s.startedAt());
          if (s.endedAt() != null) {
            item.put("endedAt", s.endedAt());
          }
          item.put("outputTokens", output);
          if (priced) {
            item.put("estCostUsd", estCost);
          }
          if (s.costUsd() != null) {
            item.put("costUsd", s.costUsd());
          }
        }
      }

      ObjectNode root = JSON.createObjectNode();
      root.put("updatedAt", Instant.now().toString());
      root.put("accountId", targetAccount);
      ObjectNode today = root.putObject("today");
      today.put("sessions", todaySessions);
      today.put("messages", todayMessages);
      today.put("inputTokens", todayInput);
      today.put("outputTokens", todayOutput);
      if (todayHasEstCost) {
        today.put("estCostUsd", todayEstCost);
      } else {
        today.putNull("estCostUsd");
      }
      if (todayHasCost) {
        today.put("costUsd", todayCost);
      } else {
        today.putNull("costUsd");
      }
      root.set("recentSessions", recent);

      writeOwnerOnlyAtomic(file(home), JSON.writeValueAsBytes(root));
    } catch (IOException | RuntimeException ignored) {
      // Cache updates are best-effort; never interrupt recording or serving.
    }
  }

  /** Writes bytes atomically to {@code target} with owner-only permissions (0700 dir / 0600 file). */
  public static void writeOwnerOnlyAtomic(Path target, byte[] bytes) throws IOException {
    Path dir = target.getParent();
    if (dir != null) {
      Files.createDirectories(dir);
      setPosix(dir, "rwx------");
    }
    Path tmp = target.resolveSibling(target.getFileName() + "." + ProcessHandle.current().pid() + ".tmp");
    try {
      Files.write(tmp, bytes);
      setPosix(tmp, "rw-------");
      Files.move(tmp, target, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
    } catch (IOException e) {
      try {
        Files.move(tmp, target, StandardCopyOption.REPLACE_EXISTING);
      } finally {
        Files.deleteIfExists(tmp);
      }
    }
  }

  private static void setPosix(Path path, String perms) {
    try {
      Files.setPosixFilePermissions(path, PosixFilePermissions.fromString(perms));
    } catch (UnsupportedOperationException | IOException ignored) {
      // Non-POSIX filesystems ignore this.
    }
  }
}
