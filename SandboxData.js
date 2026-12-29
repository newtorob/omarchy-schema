.pragma library

// Interactive Sandbox SQLite datasets for Schema when no local .sqlite3/.db
// files are discovered yet (or when exploring Sandbox mode directly).

var SANDBOX_DBS = [
  {
    key: "rails",
    name: "Rails 8 App",
    path: "sandbox://storage/production.sqlite3",
    shortPath: "storage/production.sqlite3 (Sandbox)",
    sizeMb: 14.8,
    walMb: 1.6,
    freeMb: 2.1,
    pageSize: 4096,
    pageCount: 3788,
    freelistCount: 538,
    journal: "WAL",
    foreignKeys: true,
    synchronous: "NORMAL",
    totalIndexes: 11,
    missingFkCount: 2,
    hasDbstat: true,
    tables: [
      {
        id: "users", rows: 8420, rowsEstimated: false, dataMb: 1.4, idxMb: 0.6, indexCount: 2, x: 54, y: 74,
        cols: [
          { name: "id", type: "INTEGER", pk: true, unique: true, notnull: true, fk: "", indexed: true },
          { name: "email", type: "TEXT", pk: false, unique: true, notnull: true, fk: "", indexed: true },
          { name: "handle", type: "TEXT", pk: false, unique: false, notnull: true, fk: "", indexed: true },
          { name: "plan_tier", type: "TEXT", pk: false, unique: false, notnull: false, fk: "", indexed: false },
          { name: "created_at", type: "DATETIME", pk: false, unique: false, notnull: true, fk: "", indexed: false }
        ],
        sampleCols: ["id", "handle", "email", "plan_tier"],
        sampleRows: [
          { id: 1, handle: "@dhh", email: "dhh@37signals.com", plan_tier: "pro" },
          { id: 2, handle: "@newtorob", email: "rob@omarchy.dev", plan_tier: "pro" },
          { id: 3, handle: "@alice", email: "alice@linux.org", plan_tier: "free" },
          { id: 4, handle: "@marcus", email: "marcus@rails.dev", plan_tier: "pro" }
        ],
        ddl: "CREATE TABLE users (\n  id INTEGER PRIMARY KEY,\n  email TEXT NOT NULL UNIQUE,\n  handle TEXT NOT NULL,\n  plan_tier TEXT DEFAULT 'free',\n  created_at DATETIME NOT NULL\n);\nCREATE INDEX idx_users_handle ON users(handle);"
      },
      {
        id: "posts", rows: 21540, rowsEstimated: false, dataMb: 3.6, idxMb: 1.1, indexCount: 3, x: 394, y: 74,
        cols: [
          { name: "id", type: "INTEGER", pk: true, unique: true, notnull: true, fk: "", indexed: true },
          { name: "user_id", type: "INTEGER", pk: false, unique: false, notnull: true, fk: "users.id", indexed: true },
          { name: "slug", type: "TEXT", pk: false, unique: true, notnull: true, fk: "", indexed: true },
          { name: "title", type: "TEXT", pk: false, unique: false, notnull: true, fk: "", indexed: false },
          { name: "published_at", type: "DATETIME", pk: false, unique: false, notnull: false, fk: "", indexed: true }
        ],
        sampleCols: ["id", "user_id", "slug", "title"],
        sampleRows: [
          { id: 401, user_id: 2, slug: "omarchy-atlas", title: "Live PSS & GPU Treemap in Omarchy" },
          { id: 402, user_id: 2, slug: "logit-logprobs", title: "Visualizing Local LLM Branch Graphs" },
          { id: 403, user_id: 1, slug: "rails-8-sqlite", title: "SQLite in Production with WAL Mode" }
        ],
        ddl: "CREATE TABLE posts (\n  id INTEGER PRIMARY KEY,\n  user_id INTEGER NOT NULL REFERENCES users(id),\n  slug TEXT NOT NULL UNIQUE,\n  title TEXT NOT NULL,\n  published_at DATETIME\n);\nCREATE INDEX idx_posts_user_id ON posts(user_id);\nCREATE INDEX idx_posts_pub ON posts(published_at);"
      },
      {
        id: "comments", rows: 48210, rowsEstimated: false, dataMb: 4.9, idxMb: 0.5, indexCount: 1, x: 744, y: 74,
        cols: [
          { name: "id", type: "INTEGER", pk: true, unique: true, notnull: true, fk: "", indexed: true },
          { name: "post_id", type: "INTEGER", pk: false, unique: false, notnull: true, fk: "posts.id", indexed: false },
          { name: "user_id", type: "INTEGER", pk: false, unique: false, notnull: true, fk: "users.id", indexed: false },
          { name: "body", type: "TEXT", pk: false, unique: false, notnull: true, fk: "", indexed: false },
          { name: "created_at", type: "DATETIME", pk: false, unique: false, notnull: true, fk: "", indexed: false }
        ],
        sampleCols: ["id", "post_id", "user_id", "body"],
        sampleRows: [
          { id: 9812, post_id: 401, user_id: 1, body: "Clean treemap layout." },
          { id: 9813, post_id: 402, user_id: 3, body: "Works great with llama-server." },
          { id: 9814, post_id: 402, user_id: 2, body: "Added depth-2 ghost forks." },
          { id: 9815, post_id: 403, user_id: 4, body: "WAL mode + Litestream is rock solid." }
        ],
        ddl: "CREATE TABLE comments (\n  id INTEGER PRIMARY KEY,\n  post_id INTEGER NOT NULL REFERENCES posts(id),\n  user_id INTEGER NOT NULL REFERENCES users(id),\n  body TEXT NOT NULL,\n  created_at DATETIME NOT NULL\n);\n-- Missing indexes on post_id and user_id"
      },
      {
        id: "sessions", rows: 14190, rowsEstimated: false, dataMb: 1.1, idxMb: 0.6, indexCount: 2, x: 54, y: 346,
        cols: [
          { name: "id", type: "INTEGER", pk: true, unique: true, notnull: true, fk: "", indexed: true },
          { name: "user_id", type: "INTEGER", pk: false, unique: false, notnull: true, fk: "users.id", indexed: true },
          { name: "token_hash", type: "TEXT", pk: false, unique: true, notnull: true, fk: "", indexed: true },
          { name: "ip_addr", type: "TEXT", pk: false, unique: false, notnull: false, fk: "", indexed: false }
        ],
        sampleCols: ["id", "user_id", "token_hash", "ip_addr"],
        sampleRows: [
          { id: 701, user_id: 2, token_hash: "sha256:9fa1e8...", ip_addr: "127.0.0.1" },
          { id: 702, user_id: 1, token_hash: "sha256:3bd8c2...", ip_addr: "127.0.0.1" }
        ],
        ddl: "CREATE TABLE sessions (\n  id INTEGER PRIMARY KEY,\n  user_id INTEGER NOT NULL REFERENCES users(id),\n  token_hash TEXT NOT NULL UNIQUE,\n  ip_addr TEXT\n);\nCREATE INDEX idx_sessions_user ON sessions(user_id);"
      },
      {
        id: "tags", rows: 186, rowsEstimated: false, dataMb: 0.12, idxMb: 0.08, indexCount: 1, x: 394, y: 356,
        cols: [
          { name: "id", type: "INTEGER", pk: true, unique: true, notnull: true, fk: "", indexed: true },
          { name: "name", type: "TEXT", pk: false, unique: true, notnull: true, fk: "", indexed: true }
        ],
        sampleCols: ["id", "name"],
        sampleRows: [
          { id: 1, name: "omarchy" },
          { id: 2, name: "sqlite" },
          { id: 3, name: "hyprland" },
          { id: 4, name: "rails8" }
        ],
        ddl: "CREATE TABLE tags (\n  id INTEGER PRIMARY KEY,\n  name TEXT NOT NULL UNIQUE\n);"
      },
      {
        id: "post_tags", rows: 19840, rowsEstimated: false, dataMb: 0.72, idxMb: 0.68, indexCount: 2, x: 744, y: 354,
        cols: [
          { name: "post_id", type: "INTEGER", pk: true, unique: false, notnull: true, fk: "posts.id", indexed: true },
          { name: "tag_id", type: "INTEGER", pk: true, unique: false, notnull: true, fk: "tags.id", indexed: true }
        ],
        sampleCols: ["post_id", "tag_id"],
        sampleRows: [
          { post_id: 401, tag_id: 1 },
          { post_id: 401, tag_id: 3 },
          { post_id: 402, tag_id: 1 },
          { post_id: 403, tag_id: 2 }
        ],
        ddl: "CREATE TABLE post_tags (\n  post_id INTEGER NOT NULL REFERENCES posts(id),\n  tag_id INTEGER NOT NULL REFERENCES tags(id),\n  PRIMARY KEY (post_id, tag_id)\n);\nCREATE INDEX idx_post_tags_tag ON post_tags(tag_id);"
      }
    ],
    queries: [
      {
        key: "fullscan",
        label: "Unindexed FK Scan (Slow)",
        sql: "SELECT u.handle, p.title, COUNT(c.id) AS replies\nFROM users u\nJOIN posts p ON p.user_id = u.id\nJOIN comments c ON c.post_id = p.id\nWHERE u.handle = '@newtorob'\nGROUP BY p.id\nORDER BY replies DESC;",
        touchedTables: ["users", "posts", "comments"],
        scannedTables: ["comments"],
        steps: [
          { id: 2, parent: 0, detail: "SEARCH users AS u USING INDEX idx_users_handle (handle=?)", risk: "ok", table: "users" },
          { id: 5, parent: 0, detail: "SEARCH posts AS p USING INDEX idx_posts_user_id (user_id=?)", risk: "ok", table: "posts" },
          { id: 9, parent: 0, detail: "SCAN comments AS c (FULL TABLE SCAN — 48,210 rows, missing index on post_id)", risk: "high", table: "comments" },
          { id: 14, parent: 0, detail: "USE TEMP B-TREE FOR ORDER BY", risk: "med", table: "" }
        ],
        fixedSteps: [
          { id: 2, parent: 0, detail: "SEARCH users AS u USING INDEX idx_users_handle (handle=?)", risk: "ok", table: "users" },
          { id: 5, parent: 0, detail: "SEARCH posts AS p USING INDEX idx_posts_user_id (user_id=?)", risk: "ok", table: "posts" },
          { id: 9, parent: 0, detail: "SEARCH comments AS c USING COVERING INDEX idx_comments_post_id (post_id=?)", risk: "ok", table: "comments" },
          { id: 14, parent: 0, detail: "USE TEMP B-TREE FOR ORDER BY", risk: "ok", table: "" }
        ],
        suggestions: ["CREATE INDEX idx_comments_post_id ON \"comments\"(\"post_id\");"]
      },
      {
        key: "covering",
        label: "Covering Index Join",
        sql: "SELECT p.title, t.name\nFROM posts p\nJOIN post_tags pt ON pt.post_id = p.id\nJOIN tags t ON t.id = pt.tag_id\nWHERE p.user_id = 2;",
        touchedTables: ["posts", "post_tags", "tags"],
        scannedTables: [],
        steps: [
          { id: 2, parent: 0, detail: "SEARCH posts AS p USING INDEX idx_posts_user_id (user_id=?)", risk: "ok", table: "posts" },
          { id: 5, parent: 0, detail: "SEARCH post_tags AS pt USING COVERING INDEX sqlite_autoindex_post_tags_1 (post_id=?)", risk: "ok", table: "post_tags" },
          { id: 8, parent: 0, detail: "SEARCH tags AS t USING INTEGER PRIMARY KEY (rowid=?)", risk: "ok", table: "tags" }
        ],
        fixedSteps: [],
        suggestions: []
      }
    ]
  },
  {
    key: "queue",
    name: "Solid Queue",
    path: "sandbox://storage/production_queue.sqlite3",
    shortPath: "storage/production_queue.sqlite3 (Sandbox)",
    sizeMb: 6.2,
    walMb: 0.9,
    freeMb: 0.4,
    pageSize: 4096,
    pageCount: 1587,
    freelistCount: 102,
    journal: "WAL",
    foreignKeys: true,
    synchronous: "NORMAL",
    totalIndexes: 7,
    missingFkCount: 1,
    hasDbstat: true,
    tables: [
      {
        id: "solid_queue_jobs", rows: 31400, rowsEstimated: false, dataMb: 3.1, idxMb: 1.4, indexCount: 3, x: 54, y: 158,
        cols: [
          { name: "id", type: "INTEGER", pk: true, unique: true, notnull: true, fk: "", indexed: true },
          { name: "queue_name", type: "TEXT", pk: false, unique: false, notnull: true, fk: "", indexed: true },
          { name: "class_name", type: "TEXT", pk: false, unique: false, notnull: true, fk: "", indexed: true },
          { name: "finished_at", type: "DATETIME", pk: false, unique: false, notnull: false, fk: "", indexed: true }
        ],
        sampleCols: ["id", "queue_name", "class_name", "finished_at"],
        sampleRows: [
          { id: 1001, queue_name: "mailers", class_name: "DigestMailerJob", finished_at: "2026-12-29 13:40" },
          { id: 1002, queue_name: "default", class_name: "IndexSearchJob", finished_at: null }
        ],
        ddl: "CREATE TABLE solid_queue_jobs (\n  id INTEGER PRIMARY KEY,\n  queue_name TEXT NOT NULL,\n  class_name TEXT NOT NULL,\n  finished_at DATETIME\n);\nCREATE INDEX idx_sq_queue ON solid_queue_jobs(queue_name);"
      },
      {
        id: "ready_executions", rows: 420, rowsEstimated: false, dataMb: 0.24, idxMb: 0.18, indexCount: 2, x: 408, y: 80,
        cols: [
          { name: "id", type: "INTEGER", pk: true, unique: true, notnull: true, fk: "", indexed: true },
          { name: "job_id", type: "INTEGER", pk: false, unique: true, notnull: true, fk: "solid_queue_jobs.id", indexed: true },
          { name: "priority", type: "INTEGER", pk: false, unique: false, notnull: true, fk: "", indexed: true }
        ],
        sampleCols: ["id", "job_id", "priority"],
        sampleRows: [
          { id: 88, job_id: 1002, priority: 0 },
          { id: 89, job_id: 1003, priority: 10 }
        ],
        ddl: "CREATE TABLE ready_executions (\n  id INTEGER PRIMARY KEY,\n  job_id INTEGER NOT NULL UNIQUE REFERENCES solid_queue_jobs(id),\n  priority INTEGER DEFAULT 0\n);"
      },
      {
        id: "failed_executions", rows: 14, rowsEstimated: false, dataMb: 0.10, idxMb: 0.04, indexCount: 1, x: 408, y: 314,
        cols: [
          { name: "id", type: "INTEGER", pk: true, unique: true, notnull: true, fk: "", indexed: true },
          { name: "job_id", type: "INTEGER", pk: false, unique: false, notnull: true, fk: "solid_queue_jobs.id", indexed: false },
          { name: "error_json", type: "TEXT", pk: false, unique: false, notnull: false, fk: "", indexed: false }
        ],
        sampleCols: ["id", "job_id", "error_json"],
        sampleRows: [
          { id: 1, job_id: 944, error_json: "{\"error\":\"Net::ReadTimeout\"}" }
        ],
        ddl: "CREATE TABLE failed_executions (\n  id INTEGER PRIMARY KEY,\n  job_id INTEGER NOT NULL REFERENCES solid_queue_jobs(id),\n  error_json TEXT\n);\n-- Missing index on job_id"
      },
      {
        id: "processes", rows: 6, rowsEstimated: false, dataMb: 0.04, idxMb: 0.02, indexCount: 1, x: 756, y: 194,
        cols: [
          { name: "id", type: "INTEGER", pk: true, unique: true, notnull: true, fk: "", indexed: true },
          { name: "kind", type: "TEXT", pk: false, unique: false, notnull: true, fk: "", indexed: true },
          { name: "last_heartbeat_at", type: "DATETIME", pk: false, unique: false, notnull: true, fk: "", indexed: false }
        ],
        sampleCols: ["id", "kind", "last_heartbeat_at"],
        sampleRows: [
          { id: 1, kind: "Worker", last_heartbeat_at: "2026-12-29 14:28" },
          { id: 2, kind: "Dispatcher", last_heartbeat_at: "2026-12-29 14:28" }
        ],
        ddl: "CREATE TABLE processes (\n  id INTEGER PRIMARY KEY,\n  kind TEXT NOT NULL,\n  last_heartbeat_at DATETIME NOT NULL\n);"
      }
    ],
    queries: [
      {
        key: "failed_join",
        label: "Failed Jobs Join (Slow)",
        sql: "SELECT j.class_name, f.error_json\nFROM solid_queue_jobs j\nJOIN failed_executions f ON f.job_id = j.id\nWHERE j.queue_name = 'mailers';",
        touchedTables: ["solid_queue_jobs", "failed_executions"],
        scannedTables: ["failed_executions"],
        steps: [
          { id: 2, parent: 0, detail: "SEARCH solid_queue_jobs AS j USING INDEX idx_sq_queue (queue_name=?)", risk: "ok", table: "solid_queue_jobs" },
          { id: 6, parent: 0, detail: "SCAN failed_executions AS f (missing index on job_id)", risk: "high", table: "failed_executions" }
        ],
        fixedSteps: [
          { id: 2, parent: 0, detail: "SEARCH solid_queue_jobs AS j USING INDEX idx_sq_queue (queue_name=?)", risk: "ok", table: "solid_queue_jobs" },
          { id: 6, parent: 0, detail: "SEARCH failed_executions AS f USING INDEX idx_failed_executions_job_id (job_id=?)", risk: "ok", table: "failed_executions" }
        ],
        suggestions: ["CREATE INDEX idx_failed_executions_job_id ON \"failed_executions\"(\"job_id\");"]
      }
    ]
  }
];

function getSandboxDb(key) {
  for (var i = 0; i < SANDBOX_DBS.length; i++) {
    if (SANDBOX_DBS[i].key === key) return JSON.parse(JSON.stringify(SANDBOX_DBS[i]));
  }
  return JSON.parse(JSON.stringify(SANDBOX_DBS[0]));
}
