#include "CCloudLoginsSQLite.h"
#include <stddef.h>

int cloud_logins_sqlite_enable_defensive(sqlite3 *db) {
    return sqlite3_db_config(db, SQLITE_DBCONFIG_DEFENSIVE, 1, NULL);
}
