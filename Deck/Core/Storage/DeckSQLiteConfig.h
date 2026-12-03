// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#ifndef DeckSQLiteConfig_h
#define DeckSQLiteConfig_h

#include <sqlite3.h>

/// Swift cannot call the variadic sqlite3_db_config(). Sets SQLITE_DBCONFIG_DEFENSIVE
/// and returns its previous value (0 or 1), or -1 on error.
int deck_sqlite_set_defensive(sqlite3 *db, int enabled);

#endif
