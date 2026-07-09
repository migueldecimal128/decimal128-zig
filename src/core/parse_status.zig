//! Outcome status of the decimal string parser. Core-internal.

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
