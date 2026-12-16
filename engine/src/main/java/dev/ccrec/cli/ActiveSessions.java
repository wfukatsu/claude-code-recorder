package dev.ccrec.cli;

import dev.ccrec.model.SessionRecord;
import dev.ccrec.store.RecordStore;
import java.util.Comparator;
import java.util.List;
import java.util.function.Predicate;

/**
 * The sessions of an account that were active in a period, the last active first. The store lists
 * them by when they started, where one resumed today can be behind any number of newer ones, so all
 * of them are looked through before the limit applies.
 *
 * @param since where the period begins, in epoch milliseconds; 0 for all time
 * @param capped whether the period has more sessions than these
 */
public record ActiveSessions(List<SessionRecord> sessions, long since, boolean capped) {

  /** @param days how far back the period goes; 0 or less for all time */
  public static ActiveSessions of(RecordStore store, String accountId, int days, int most) {
    long since = days <= 0 ? 0L : System.currentTimeMillis() - days * 86_400_000L;
    return of(store, accountId, since, Long.MAX_VALUE, session -> true, most);
  }

  /** @param until where the period ends; a session that started after it is not in it */
  public static ActiveSessions of(
      RecordStore store, String accountId, long since, long until, Predicate<SessionRecord> wanted, int most) {
    List<SessionRecord> active =
        store.sessions(accountId, Integer.MAX_VALUE).stream()
            .filter(session -> lastActivity(session) >= since && session.startedAt() <= until)
            .filter(wanted)
            .sorted(Comparator.comparingLong(ActiveSessions::lastActivity).reversed())
            .toList();
    return new ActiveSessions(active.subList(0, Math.min(most, active.size())), since, active.size() > most);
  }

  public static long lastActivity(SessionRecord session) {
    return session.endedAt() != null ? session.endedAt() : session.startedAt();
  }
}
