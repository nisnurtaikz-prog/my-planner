/// Миграции схемы. Индекс в списке + 1 = версия (PRAGMA user_version).
/// Только добавлять новые элементы в конец; старые не менять.
const migrations = <List<String>>[
  // v1
  [
    '''CREATE TABLE projects(
      id TEXT PRIMARY KEY, kind TEXT NOT NULL DEFAULT 'project', title TEXT NOT NULL, description TEXT NOT NULL DEFAULT '',
      parent_id TEXT REFERENCES projects(id) ON DELETE SET NULL, color INTEGER NOT NULL, sort REAL NOT NULL DEFAULT 0,
      view TEXT NOT NULL DEFAULT 'list', archived_at INTEGER, deleted_at INTEGER,
      created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)''',
    '''CREATE TABLE sections(
      id TEXT PRIMARY KEY, project_id TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
      title TEXT NOT NULL, sort REAL NOT NULL DEFAULT 0, deleted_at INTEGER)''',
    '''CREATE TABLE series(
      id TEXT PRIMARY KEY, template_id TEXT NOT NULL, rule TEXT NOT NULL, generated_until TEXT)''',
    '''CREATE TABLE tasks(
      id TEXT PRIMARY KEY, kind TEXT NOT NULL DEFAULT 'task', title TEXT NOT NULL DEFAULT '', notes TEXT NOT NULL DEFAULT '',
      project_id TEXT REFERENCES projects(id) ON DELETE SET NULL,
      section_id TEXT REFERENCES sections(id) ON DELETE SET NULL,
      parent_id TEXT REFERENCES tasks(id) ON DELETE CASCADE,
      status TEXT NOT NULL DEFAULT 'open', done_today INTEGER NOT NULL DEFAULT 0, priority INTEGER NOT NULL DEFAULT 0,
      date TEXT, time TEXT, end_time TEXT, duration_min INTEGER, deadline TEXT,
      someday INTEGER NOT NULL DEFAULT 0, evening INTEGER NOT NULL DEFAULT 0, pinned INTEGER NOT NULL DEFAULT 0,
      sort REAL NOT NULL DEFAULT 0,
      series_id TEXT REFERENCES series(id) ON DELETE CASCADE, occurrence_date TEXT,
      is_template INTEGER NOT NULL DEFAULT 0, detached INTEGER NOT NULL DEFAULT 0, time_zone TEXT,
      encrypted INTEGER NOT NULL DEFAULT 0, enc_blob TEXT,
      completed_at INTEGER, archived_at INTEGER, deleted_at INTEGER,
      created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)''',
    // Ключ против дублей экземпляров серии.
    'CREATE UNIQUE INDEX ux_tasks_series_occ ON tasks(series_id, occurrence_date) WHERE is_template = 0 AND series_id IS NOT NULL',
    'CREATE INDEX ix_tasks_date ON tasks(date)',
    'CREATE INDEX ix_tasks_project ON tasks(project_id)',
    'CREATE INDEX ix_tasks_parent ON tasks(parent_id)',
    '''CREATE TABLE tags(id TEXT PRIMARY KEY, title TEXT NOT NULL, color INTEGER NOT NULL, sort REAL NOT NULL DEFAULT 0)''',
    '''CREATE TABLE task_tags(
      task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
      tag_id TEXT NOT NULL REFERENCES tags(id) ON DELETE CASCADE, PRIMARY KEY(task_id, tag_id))''',
    '''CREATE TABLE checklist_items(
      id TEXT PRIMARY KEY, task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
      title TEXT NOT NULL, done INTEGER NOT NULL DEFAULT 0, sort REAL NOT NULL DEFAULT 0)''',
    '''CREATE TABLE reminders(
      id TEXT PRIMARY KEY, task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
      anchor TEXT NOT NULL DEFAULT 'start', offset_min INTEGER NOT NULL DEFAULT 0, alarm INTEGER NOT NULL DEFAULT 0)''',
    // Ручной перенос («Отложить»): момент в UTC вместо расчётного.
    '''CREATE TABLE snoozes(
      reminder_key TEXT PRIMARY KEY, task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE, fire_at INTEGER NOT NULL)''',
    // Что сейчас поставлено в систему — для отмены устаревших.
    '''CREATE TABLE scheduled_notifications(
      notif_id INTEGER PRIMARY KEY, reminder_key TEXT NOT NULL UNIQUE, task_id TEXT NOT NULL, fire_at INTEGER NOT NULL)''',
    '''CREATE TABLE reminder_log(
      id INTEGER PRIMARY KEY AUTOINCREMENT, task_id TEXT, title TEXT NOT NULL, fired_at INTEGER NOT NULL, action TEXT)''',
    '''CREATE TABLE habits(
      id TEXT PRIMARY KEY, title TEXT NOT NULL, description TEXT NOT NULL DEFAULT '', color INTEGER NOT NULL,
      weekdays TEXT NOT NULL DEFAULT '', sort REAL NOT NULL DEFAULT 0, archived_at INTEGER, created_at INTEGER NOT NULL)''',
    '''CREATE TABLE habit_marks(
      habit_id TEXT NOT NULL REFERENCES habits(id) ON DELETE CASCADE, date TEXT NOT NULL, state INTEGER NOT NULL,
      PRIMARY KEY(habit_id, date))''',
    '''CREATE TABLE attachments(
      id TEXT PRIMARY KEY, task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
      path TEXT NOT NULL, name TEXT NOT NULL, mime TEXT NOT NULL DEFAULT '', size INTEGER NOT NULL DEFAULT 0,
      created_at INTEGER NOT NULL)''',
    '''CREATE TABLE timer_sessions(
      id TEXT PRIMARY KEY, task_id TEXT REFERENCES tasks(id) ON DELETE SET NULL, kind TEXT NOT NULL,
      started_at INTEGER NOT NULL, ended_at INTEGER NOT NULL, duration_sec INTEGER NOT NULL, completed INTEGER NOT NULL)''',
    '''CREATE TABLE saved_filters(id TEXT PRIMARY KEY, title TEXT NOT NULL, query TEXT NOT NULL, sort REAL NOT NULL DEFAULT 0)''',
    '''CREATE TABLE favorites(
      id TEXT PRIMARY KEY, entity_type TEXT NOT NULL, entity_id TEXT NOT NULL, sort REAL NOT NULL DEFAULT 0,
      UNIQUE(entity_type, entity_id))''',
    '''CREATE TABLE geo_reminders(
      task_id TEXT PRIMARY KEY REFERENCES tasks(id) ON DELETE CASCADE, label TEXT NOT NULL,
      lat REAL NOT NULL, lng REAL NOT NULL, radius_m INTEGER NOT NULL, on_enter INTEGER NOT NULL DEFAULT 1)''',
    '''CREATE TABLE settings(k TEXT PRIMARY KEY, v TEXT NOT NULL)''',
  ],
  // v2: «Без приоритета» нет (wiki prioritet) — по умолчанию средний.
  ['UPDATE tasks SET priority = 2 WHERE priority = 0'],
  // v3: вложенные теги; удалили родителя — дети выходят на верхний уровень.
  ['ALTER TABLE tags ADD COLUMN parent_id TEXT REFERENCES tags(id) ON DELETE SET NULL'],
  // v4: эмодзи проекта (wiki sozdanie-proekta).
  ['ALTER TABLE projects ADD COLUMN icon TEXT'],
  // v5: канбан (wiki kanban-v-proektax, kanban-v-segodnya). board — id проекта или 'today'.
  // Нет строки в board_cards — задача в первой колонке; удалили колонку — её задачи уходят в первую.
  [
    'CREATE TABLE board_columns(id TEXT PRIMARY KEY, board TEXT NOT NULL, title TEXT NOT NULL, sort REAL NOT NULL DEFAULT 0)',
    '''CREATE TABLE board_cards(
      board TEXT NOT NULL, task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
      column_id TEXT NOT NULL REFERENCES board_columns(id) ON DELETE CASCADE, PRIMARY KEY(board, task_id))''',
  ],
  // v6: связи задача ↔ событие календаря телефона (#60). Без внешнего ключа: стёртая задача — повод удалить событие.
  // Не в бэкапе: id событий принадлежат этому телефону.
  [
    '''CREATE TABLE cal_links(task_id TEXT PRIMARY KEY, cal_id TEXT NOT NULL, event_id TEXT NOT NULL,
      task_fp TEXT NOT NULL, event_fp TEXT NOT NULL)''',
  ],
  // v7: многодневные задачи — последний день (wiki calendar).
  ['ALTER TABLE tasks ADD COLUMN end_date TEXT'],
  // v8: серии, осиротевшие из-за бага «Снять повтор» (шаблон уже обычная задача), плодили копии без series_id.
  ['DELETE FROM series WHERE template_id IN (SELECT id FROM tasks WHERE series_id IS NULL)'],
];

/// Таблицы в порядке, безопасном для вставки при восстановлении бэкапа (родители раньше детей).
const backupTables = [
  'projects', 'sections', 'series', 'tasks', 'tags', 'task_tags', 'checklist_items', 'reminders', 'snoozes',
  'reminder_log', 'habits', 'habit_marks', 'attachments', 'timer_sessions', 'saved_filters', 'favorites',
  'geo_reminders', 'settings', 'board_columns', 'board_cards',
];
