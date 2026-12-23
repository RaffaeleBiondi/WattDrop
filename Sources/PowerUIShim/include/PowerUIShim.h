#pragma once
#include <stdbool.h>

/// The limit macOS holds, in percent, or -1 if it cannot be read.
int wd_charge_limit_read(void);
