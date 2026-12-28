// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! Internal status returned by the numeric parser, mapped to an InvalidCause / result
//! by the caller. A diagnostic tag only; the integer values are not load-bearing.

pub const ParseStatus = enum {
    EMPTY_STRING,
    FAILURE_PARSING_INFINITY,
    FAILURE_PARSING_NAN,
    DOUBLE_DOT,
    NO_COEFFICIENT_DIGIT,
    NO_EXPONENT_DIGIT,
    UNEXPECTED_CHAR,
    INVALID_UNDERSCORE_LOCATION,
    INVALID_FORMAT,
    SUCCESS,
};
