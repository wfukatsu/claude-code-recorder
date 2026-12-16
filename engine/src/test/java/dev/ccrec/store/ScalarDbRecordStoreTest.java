package dev.ccrec.store;

import static org.junit.jupiter.api.Assertions.assertEquals;

import dev.ccrec.model.IngestState;
import dev.ccrec.model.MessageRecord;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Properties;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class ScalarDbRecordStoreTest {

  @Test
  void whatWasUsedIsReadWithoutTheRest(@TempDir Path dir) {
    Properties properties = new Properties();
    properties.setProperty("scalar.db.storage", "jdbc");
    properties.setProperty(
        "scalar.db.contact_points", "jdbc:sqlite:" + dir.resolve("test.sqlite3") + "?busy_timeout=10000");
    properties.setProperty("scalar.db.username", "");
    properties.setProperty("scalar.db.password", "");
    properties.setProperty("scalar.db.transaction_manager", "consensus-commit");
    List<MessageRecord> all = new ArrayList<>();
    for (String kind :
        List.of(
            "user_prompt", "context/instructions", "context/hook_success", "context/nested_memory", "thinking",
            "assistant_text", "assistant_server_tool_use", "tool_use", "tool_result", "user_meta", "unknown", "system")) {
      all.add(record("s1", all.size(), kind, null));
    }
    all.add(record("s1", all.size(), "unknown", 5L));
    MessageRecord others = record("s2", 0, "tool_use", null);
    try (RecordStore store = new ScalarDbRecordStore(properties)) {
      store.writeBatch(all, Map.of(), new IngestState("h", "p", "/p", 0, 0, null, null), null);
      store.writeBatch(List.of(others), Map.of(), new IngestState("h", "q", "/q", 0, 0, null, null), null);
      assertEquals(all, store.messages("s1"));
      assertEquals(
          List.of(all.get(0), all.get(1), all.get(3), all.get(4), all.get(5), all.get(6), all.get(7), all.get(9), all.get(12)),
          store.usageMessages("s1"));
    }
  }

  private static MessageRecord record(String session, int line, String kind, Long tokens) {
    String[] parts = kind.split("/");
    return new MessageRecord(
        session, MessageRecord.MAIN_AGENT, line, 0, "me", parts[0], parts.length > 1 ? parts[1] : null, 1L, null, null, null,
        null, null, null, null, 0, "x", tokens, null, null, null, null, null, null, null, null, null);
  }
}
