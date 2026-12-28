#include "sqlite_shim.h"

// CSQLite has no logic of its own. Xcode needs one object file for every
// Clang target that a Swift target depends on, so this file gives it one.
// The function is never called.
int webfind_csqlite_link_marker(void) {
    return SQLITE_VERSION_NUMBER > 0 ? 1 : 0;
}
