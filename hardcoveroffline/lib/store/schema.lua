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
}
