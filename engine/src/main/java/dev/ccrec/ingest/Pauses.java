package dev.ccrec.ingest;

import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.NoSuchFileException;
import java.nio.file.Path;
import java.time.Instant;
import java.time.format.DateTimeParseException;
import java.util.ArrayList;
import java.util.List;

/**
 * When recording was paused. What was said during a pause is not recorded, also when the session goes
 * on after it and its transcript is read then.
 *
 * <p>The hooks' side writes two files in the recorder's home: {@code paused}, there while recording is
 * paused, with the time it began; and {@code pauses.log}, a line for each pause that ended, with the
 * times it began and ended.
 */
public final class Pauses {

  /** For transcripts read where nobody pauses anything. */
  public static final Pauses NONE = new Pauses(null);

  private record Pause(long from, long until) {}

  private final Path home;
  private List<Pause> pauses = List.of();
  private long readAt = Long.MIN_VALUE;

  public Pauses(Path home) {
    this.home = home;
  }

  /** Whether recording was paused at this time, in milliseconds since the epoch. */
  public synchronized boolean cover(long ts) {
    if (home == null) {
      return false;
    }
    // What was said after the files were read may fall in a pause that began since, or after the end
    // of one that was still on.
    if (ts >= readAt) {
      long now = System.currentTimeMillis();
      pauses = read();
      readAt = now;
    }
    return pauses.stream().anyMatch(pause -> ts >= pause.from && ts < pause.until);
  }

  private List<Pause> read() {
    List<Pause> read = new ArrayList<>();
    try {
      // The pause still on first: ending it writes the line before it removes the file, so that one
      // of the two has it at any time.
      Path marker = home.resolve("paused");
      try {
        Long from = millis(Files.readString(marker).strip());
        // Up to 1.7.0, the file was empty.
        read.add(
            new Pause(from != null ? from : Files.getLastModifiedTime(marker).toMillis(), Long.MAX_VALUE));
      } catch (NoSuchFileException e) {
        // Recording is on.
      }
      for (String line : Files.readString(home.resolve("pauses.log"), StandardCharsets.UTF_8).split("\n")) {
        String[] times = line.strip().split("\\s+");
        Long from = times.length == 2 ? millis(times[0]) : null;
        Long until = times.length == 2 ? millis(times[1]) : null;
        if (from != null && until != null) {
          read.add(new Pause(from, until));
        }
      }
    } catch (NoSuchFileException e) {
      // No pause has ended yet.
    } catch (IOException e) {
      // Recording what was to be left out cannot be taken back; failing can.
      throw new UncheckedIOException("the times recording was paused cannot be read", e);
    }
    return read;
  }

  private static Long millis(String time) {
    try {
      return Instant.parse(time).toEpochMilli();
    } catch (DateTimeParseException e) {
      return null;
    }
  }
}
