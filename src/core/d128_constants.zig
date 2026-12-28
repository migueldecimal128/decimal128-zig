// SPDX-FileCopyrightText: 2026 MiguelDecimal128
// SPDX-License-Identifier: MIT

//! ASCII byte constants used by the parse, print and codec text paths. The names
//! (ascii_*) are the same in every port, so the case-sensitive A/a distinction
//! survives. Powers of ten are not here: every power is read through the
//! pow10_128_dw0/pow10_128_dw1 dword surface of the Primitive tables.
//!
//!     0 1 2 3 4 5 6 7 8 9 A B C D E F
//! 2  SP ! " # $ % & ' ( ) * + , - . /
//! 3   0 1 2 3 4 5 6 7 8 9 : ; < = > ?
//! 4   @ A B C D E F G H I J K L M N O
//! 5   P Q R S T U V W X Y Z [ \ ] ^ _
//! 6   ` a b c d e f g h i j k l m n o
//! 7   p q r s t u v w x y z { | } ~ DEL

pub const ascii_minus: u8 = 0x2D;
pub const ascii_plus: u8 = 0x2B;
pub const ascii_dot: u8 = 0x2E;
pub const ascii_underbar: u8 = 0x5F;
pub const ascii_lParen: u8 = 0x28;
pub const ascii_rParen: u8 = 0x29;
pub const ascii_lSquare: u8 = 0x5B;
pub const ascii_rSquare: u8 = 0x5D;
pub const ascii_lCurly: u8 = 0x7B;
pub const ascii_rCurly: u8 = 0x7D;
pub const ascii_lAngle: u8 = 0x3C;
pub const ascii_rAngle: u8 = 0x3E;

pub const ascii_0: u8 = 0x30;
pub const ascii_1: u8 = 0x31;
pub const ascii_2: u8 = 0x32;
pub const ascii_3: u8 = 0x33;
pub const ascii_4: u8 = 0x34;
pub const ascii_5: u8 = 0x35;
pub const ascii_6: u8 = 0x36;
pub const ascii_7: u8 = 0x37;
pub const ascii_8: u8 = 0x38;
pub const ascii_9: u8 = 0x39;

pub const ascii_A: u8 = 0x41;
pub const ascii_E: u8 = 0x45;
pub const ascii_N: u8 = 0x4E;

pub const ascii_a: u8 = 0x61;
pub const ascii_e: u8 = 0x65;
pub const ascii_f: u8 = 0x66;
pub const ascii_i: u8 = 0x69;
pub const ascii_n: u8 = 0x6E;
pub const ascii_q: u8 = 0x71;
pub const ascii_s: u8 = 0x73;
pub const ascii_t: u8 = 0x74;
pub const ascii_y: u8 = 0x79;
