local json = require("json")

-- Schema steps of the plugin database in order; meta.schema_version is the index of the last applied one.
return {
  [[
    CREATE TABLE book (
      id INTEGER PRIMARY KEY, md5 TEXT UNIQUE, pb_book_id INTEGER, source TEXT NOT NULL,
      title TEXT, authors TEXT, isbn TEXT, file_path TEXT, last_open INTEGER
    );
    CREATE TABLE link (
      id INTEGER PRIMARY KEY, book_id INTEGER NOT NULL REFERENCES book(id),
      hc_book_id INTEGER NOT NULL, hc_edition_id INTEGER, edition_pages INTEGER, method TEXT NOT NULL,
      confirmed INTEGER NOT NULL DEFAULT 0, active INTEGER NOT NULL DEFAULT 1, user_book_id INTEGER,
      created_shelf INTEGER NOT NULL DEFAULT 0, remote_before TEXT, remote_seen TEXT, created_at INTEGER NOT NULL
    );
    CREATE INDEX link_book_active ON link(book_id, active);
    CREATE TABLE action (
      id INTEGER PRIMARY KEY, book_id INTEGER NOT NULL REFERENCES book(id),
      link_id INTEGER NOT NULL REFERENCES link(id), read_no INTEGER NOT NULL DEFAULT 1,
      type TEXT NOT NULL, key TEXT NOT NULL, payload TEXT, occurred_at INTEGER, source TEXT,
      state TEXT NOT NULL DEFAULT 'pending', sent_payload TEXT, remote_id INTEGER,
      attempts INTEGER NOT NULL DEFAULT 0, last_error TEXT, sent_at INTEGER, run_id INTEGER,
      UNIQUE(link_id, key)
    );
    CREATE INDEX action_book_state ON action(book_id, state);
    CREATE INDEX action_state ON action(state);
    CREATE TABLE plan_item (
      book_id INTEGER PRIMARY KEY REFERENCES book(id), state TEXT NOT NULL DEFAULT 'new',
      candidates TEXT, suggest_status TEXT, suggest_reason TEXT, status TEXT,
      started_at INTEGER, finished_at INTEGER, rating REAL, daily INTEGER, decided_at INTEGER
    );
    CREATE INDEX plan_item_state ON plan_item(state);
    CREATE TABLE sync_run (
      id INTEGER PRIMARY KEY, started_at INTEGER NOT NULL, finished_at INTEGER, result TEXT,
      sent INTEGER NOT NULL DEFAULT 0, failed INTEGER NOT NULL DEFAULT 0
    );
  ]],
  [[
    ALTER TABLE link ADD COLUMN title TEXT;
    ALTER TABLE link ADD COLUMN edition_label TEXT;
    CREATE INDEX sync_run_result ON sync_run(result);
  ]],
  -- Statuses were TEXT and read back as "3.0"; SQLite cannot change a column type, so the table is rebuilt.
  -- link.derived_day: the last statistics day already turned into day actions, deriveDays reads from there on.
  [[
    CREATE TABLE plan_item_new (
      book_id INTEGER PRIMARY KEY REFERENCES book(id), state TEXT NOT NULL DEFAULT 'new',
      candidates TEXT, suggest_status INTEGER, suggest_reason TEXT, status INTEGER,
      started_at INTEGER, finished_at INTEGER, rating REAL, daily INTEGER, decided_at INTEGER
    );
    INSERT INTO plan_item_new SELECT book_id, state, candidates, CAST(suggest_status AS INTEGER), suggest_reason,
      CAST(status AS INTEGER), started_at, finished_at, rating, daily, decided_at FROM plan_item;
    DROP TABLE plan_item;
    ALTER TABLE plan_item_new RENAME TO plan_item;
    CREATE INDEX plan_item_state ON plan_item(state);
    ALTER TABLE link ADD COLUMN derived_day TEXT;
  ]],
  -- plan_item.remote: the shelf as the plan saw it, for the card. suggest_params: values for the reason
  -- key in suggest_reason, translated when shown. book.sidecar_status: the sidecar summary.status of the last plan.
  [[
    ALTER TABLE plan_item ADD COLUMN remote TEXT;
    ALTER TABLE plan_item ADD COLUMN suggest_params TEXT;
    ALTER TABLE book ADD COLUMN sidecar_status TEXT;
    CREATE INDEX link_active_book ON link(active, hc_book_id);
  ]],
  -- action.next_payload: a payload recorded while the action was in flight, queued once the send settles.
  [[
    ALTER TABLE action ADD COLUMN next_payload TEXT;
  ]],
  -- Volumes: several local files of one Hardcover book go out as one read. link.volume_group is the book_id of
  -- the group's first member; book.pages is KOReader's page count, the weight of a volume in the combined progress.
  [[
    ALTER TABLE link ADD COLUMN volume_group INTEGER;
    ALTER TABLE book ADD COLUMN pages INTEGER;
    CREATE INDEX link_volume_group ON link(volume_group, active);
  ]],
  -- Two decided books already linked to one Hardcover book are volumes of it (before groups each was sent as the
  -- whole book): they become one group, keyed by the smaller book id; volumeGroup orders it by reading days.
  [[
    UPDATE link SET volume_group = (
      SELECT min(other.book_id) FROM link other JOIN plan_item ON plan_item.book_id = other.book_id
      WHERE other.active = 1 AND other.hc_book_id = link.hc_book_id AND plan_item.decided_at IS NOT NULL
        AND plan_item.status IS NOT NULL)
    WHERE active = 1 AND volume_group IS NULL AND 1 < (
      SELECT count(*) FROM link other JOIN plan_item ON plan_item.book_id = other.book_id
      WHERE other.active = 1 AND other.hc_book_id = link.hc_book_id AND plan_item.decided_at IS NOT NULL
        AND plan_item.status IS NOT NULL)
      AND book_id IN (SELECT book_id FROM plan_item WHERE decided_at IS NOT NULL AND status IS NOT NULL);
  ]],
  -- plan_item.volume_of: the card's answer in the volumes dialog until the card is decided (0 = «No»).
  [[
    ALTER TABLE plan_item ADD COLUMN volume_of INTEGER;
  ]],
  -- Payloads written before keys were sorted: re-encoded once, or the next re-derived day would look changed.
  function(store)
    for _, row in ipairs(store.queryRows("SELECT id, payload, sent_payload, next_payload FROM action")) do
      store.run("UPDATE action SET payload = ?, sent_payload = ?, next_payload = ? WHERE id = ?",
        store.encode(row.payload), store.encode(row.sent_payload),
        row.next_payload and store.encode(json.decode(row.next_payload)), row.id)
    end
  end,
  -- The sync result reads what one run sent.
  [[
    CREATE INDEX IF NOT EXISTS action_run ON action(run_id);
  ]],
}
