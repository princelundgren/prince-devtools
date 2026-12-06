#ifndef C_CLOUD_LOGINS_SQLITE_H
#define C_CLOUD_LOGINS_SQLITE_H

#include <sqlite3.h>

/// Enables `SQLITE_DBCONFIG_DEFENSIVE` on `db`. Wrapped in C because `sqlite3_db_config` is
/// variadic and cannot be called safely from Swift on ARM64.
int cloud_logins_sqlite_enable_defensive(sqlite3 *db);

#endif
