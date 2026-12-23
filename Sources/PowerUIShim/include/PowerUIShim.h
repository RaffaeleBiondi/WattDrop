#pragma once

/// The way to macOS's own charge limit. It goes through a private framework,
/// so everything is looked up while running and anything missing is an error
/// code, never a crash.
///
/// Results below zero are errors.
enum {
    WD_LIMIT_OK = 0,
    /// The framework, the class or one of its methods is not what it was.
    WD_LIMIT_UNAVAILABLE = -1,
    /// macOS answered with an error, or with something that is no percentage.
    WD_LIMIT_NO_ANSWER = -2,
    WD_LIMIT_OUT_OF_RANGE = -3,
    WD_LIMIT_NOT_ROOT = -4,
    /// The preference could not be stored.
    WD_LIMIT_NOT_SAVED = -5,
    /// A write that did not take place, because macOS did not answer beforehand.
    WD_LIMIT_NOT_ASKED = -6,
};

/// The limit macOS holds, in percent, or an error. Works without root.
int wd_charge_limit_read(void);

/// Asks macOS to hold any limit from 20 to 100. Root only. WD_LIMIT_OK means
/// that the request was handed over: macOS takes a few seconds to act on it,
/// and only reading the limit back proves that it did.
int wd_charge_limit_write(int percent);
