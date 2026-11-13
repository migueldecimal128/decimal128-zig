//! U256 decimal parse/print (§3.4; debug + test support). The core compute path
//! never touches them. Parsing accumulates 19-digit chunks through
//! fusedMulPow10Add; printing extracts 19-digit chunks via the 256/64 divide.
//! Printing writes into a caller buffer (D-Z7 — no allocator on the core path).

const std = @import("std");
const U256 = @import("u256.zig").U256;
const digitLen_int_256 = @import("calc_bit_len_digit_len.zig").digitLen_int_256;
const fusedMulPow10Add_256_256x64 = @import("mul_pow10.zig").fusedMulPow10Add_256_256x64;
const divRem256by64_typed = @import("u256_divrem64.zig").divRem256by64_typed;
const impossible = @import("../verify.zig").impossible;

/// Parses a non-negative decimal string (underscores allowed) into a U256.
/// Aborts on a non-digit or more than 77 significant digits.
pub fn u256_from_decimal(s: []const u8) U256 {
    var result = U256.zero();
    var accumulator19: u64 = 0;
    var accumulator19_digit_count: i64 = 0;
    var total_significant_digits: i64 = 0;
    var seen_non_zero = false;

    var k: usize = 0;
    while (k < s.len) {
        const byte = s[k];
        k += 1;
        if (byte == 0x5F) { // '_'
            continue;
        }
        if ((byte < 0x30) or (byte > 0x39)) {
            impossible("u256_from_decimal: invalid character");
        }
        const digit: u64 = byte - 0x30;

        // Leading-zero stripping: skip '0' until a non-zero is seen.
        if (!seen_non_zero) {
            if (digit == 0) {
                continue;
            }
            seen_non_zero = true;
        }

        total_significant_digits += 1;
        if (total_significant_digits > 77) {
            impossible("u256_from_decimal: more than 77 significant digits");
        }

        accumulator19 = accumulator19 *% 10 +% digit;
        accumulator19_digit_count += 1;

        if (accumulator19_digit_count == 19) {
            result = fusedMulPow10Add_256_256x64(result, 19, accumulator19);
            accumulator19 = 0;
            accumulator19_digit_count = 0;
        }
    }

    // Tail flush.
    if (accumulator19_digit_count > 0) {
        result = fusedMulPow10Add_256_256x64(result, accumulator19_digit_count, accumulator19);
    }
    return result;
}

/// Renders a U256 as a decimal string into `out` (must hold >= 78 bytes),
/// returning the written slice.
pub fn u256_to_decimal(x: U256, out: []u8) []const u8 {
    var digit_count = digitLen_int_256(x.dw0(), x.dw1(), x.dw2(), x.dw3());
    if (digit_count == 0) {
        out[0] = '0';
        return out[0..1];
    }
    // Extract 19-digit chunks from the low end (10^19 fits u64, so the 256/64
    // divide gives a hardware 128/64 per limb); collect them, emit high-first.
    const chunk_divisor: u64 = 10_000_000_000_000_000_000;
    var chunks: [8]u64 = undefined;
    var nchunks: usize = 0;
    var current = x;
    while (digit_count > 19) {
        const qr = divRem256by64_typed(current, chunk_divisor);
        chunks[nchunks] = @bitCast(qr.remDw0);
        nchunks += 1;
        current = U256.new(qr.quotDw0, qr.quotDw1, qr.quotDw2, qr.quotDw3);
        digit_count -= 19;
    }
    var w: usize = 0;
    // Most-significant chunk: the remaining digits all live in the low half.
    const head = std.fmt.bufPrint(out[w..], "{d}", .{current.lo()}) catch unreachable;
    w += head.len;
    var i = nchunks;
    while (i > 0) {
        i -= 1;
        const c = std.fmt.bufPrint(out[w..], "{d:0>19}", .{chunks[i]}) catch unreachable;
        w += c.len;
    }
    return out[0..w];
}

const expectEqualStrings = std.testing.expectEqualStrings;
const expectEqual = std.testing.expectEqual;

test "parse then print round-trips" {
    var buf: [96]u8 = undefined;
    const cases = [_][]const u8{
        "0",
        "1",
        "1234567890",
        "10000000000000000000", // 10^19
        "12345678901234567890123456789012345678901234567890", // 50 digits
        "99999999999999999999999999999999999999999999999999999999999999999999999999999", // 77 nines (max)
    };
    for (cases) |c| {
        const v = u256_from_decimal(c);
        try expectEqualStrings(c, u256_to_decimal(v, &buf));
    }
}

test "parse ignores underscores and leading zeros" {
    const v = u256_from_decimal("00_123_456");
    try expectEqual(@as(u256, 123456), v.v);
}
