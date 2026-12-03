// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#include "DeckSQLiteConfig.h"

int deck_sqlite_set_defensive(sqlite3 *db, int enabled) {
    int previous = 0;
    if (sqlite3_db_config(db, SQLITE_DBCONFIG_DEFENSIVE, -1, &previous) != SQLITE_OK) return -1;
    int current = 0;
    if (sqlite3_db_config(db, SQLITE_DBCONFIG_DEFENSIVE, enabled, &current) != SQLITE_OK) return -1;
    return previous;
}
